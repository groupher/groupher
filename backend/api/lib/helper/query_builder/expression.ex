defmodule Helper.QueryBuilder.Expression do
  @moduledoc """
  校验领域已绑定的内部查询树。成功保留原树，失败整单返回错误。
  调用方负责授权、字段声明及预算。此模块不读取时钟或执行查询。

      内部树与领域字段表 -> Expression.validate -> 已校验树或错误
  """

  @comparisons [:eq, :gt, :gte, :lt, :lte]
  @operations %{
    enum: [:eq, :in],
    reference: [:eq, :in],
    integer: @comparisons,
    float: @comparisons,
    utc_datetime: [:within | @comparisons],
    text: [:contains, :prefix],
    boolean: [:eq]
  }
  @budget_keys [:max_depth, :max_leaves, :max_in_values, :max_text_bytes]
  @min_integer -9_223_372_036_854_775_808
  @max_integer 9_223_372_036_854_775_807
  @max_seconds Date.diff(~D[9999-12-31], ~D[0000-01-01]) * 86_400

  @type reason ::
          :invalid_shape
          | :unknown_field
          | :unsupported_operation
          | :invalid_type
          | :invalid_value
          | :invalid_limits
          | :budget_exceeded

  @doc """
  根深度从 1 开始。重复叶子和集合成员均按原始输入计数。
  字段声明包括 type、ops、nullable，枚举另给 values，引用另给 value_type。
  """
  @spec validate(term(), map(), map()) :: {:ok, term()} | {:error, reason()}
  def validate(tree, fields, limits) when is_map(fields) and is_map(limits) do
    with {:ok, _} <- validate_limits(limits),
         {:ok, _} <- walk(tree, fields, limits, 1, 0) do
      {:ok, tree}
    end
  end

  def validate(_, _, _), do: {:error, :invalid_shape}

  defp validate_limits(limits) do
    if Enum.all?(@budget_keys, fn key ->
         value = Map.get(limits, key)
         is_integer(value) and value > 0
       end) do
      {:ok, limits}
    else
      {:error, :invalid_limits}
    end
  end

  defp walk(_, _, limits, depth, _) when depth > limits.max_depth, do: {:error, :budget_exceeded}

  defp walk({op, [_ | _] = children}, fields, limits, depth, leaves) when op in [:and, :or] do
    walk_children(children, fields, limits, depth + 1, leaves)
  end

  defp walk({:not, child}, fields, limits, depth, leaves) do
    walk(child, fields, limits, depth + 1, leaves)
  end

  defp walk({:is_null, field}, fields, limits, _, leaves) do
    leaf(:is_null, field, nil, fields, limits, leaves)
  end

  defp walk({op, field, value}, fields, limits, _, leaves)
       when is_atom(op) and op not in [:and, :or, :not, :is_null] do
    leaf(op, field, value, fields, limits, leaves)
  end

  defp walk(_, _, _, _, _), do: {:error, :invalid_shape}

  defp walk_children([], _, _, _, leaves), do: {:ok, leaves}

  defp walk_children([child | rest], fields, limits, depth, leaves) do
    with {:ok, count} <- walk(child, fields, limits, depth, leaves) do
      walk_children(rest, fields, limits, depth, count)
    end
  end

  defp walk_children(_, _, _, _, _), do: {:error, :invalid_shape}

  defp leaf(_, _, _, _, limits, leaves) when leaves >= limits.max_leaves do
    {:error, :budget_exceeded}
  end

  defp leaf(op, field, value, fields, limits, leaves) do
    with {:ok, spec} <- field_spec(fields, field),
         {:ok, _} <- operation(spec, op),
         {:ok, _} <- validate_value(op, spec, value, limits) do
      {:ok, leaves + 1}
    end
  end

  defp field_spec(fields, field) when is_atom(field) and field not in [nil, true, false] do
    case Map.fetch(fields, field) do
      {:ok, %{type: type, ops: ops, nullable: nullable} = spec}
      when is_map_key(@operations, type) and is_list(ops) and is_boolean(nullable) ->
        {:ok, spec}

      {:ok, _} ->
        {:error, :invalid_type}

      :error ->
        {:error, :unknown_field}
    end
  end

  defp field_spec(_, _), do: {:error, :unknown_field}

  defp operation(spec, op) do
    allowed = if op == :is_null, do: spec.nullable, else: op in @operations[spec.type]

    if allowed and op in spec.ops do
      {:ok, op}
    else
      {:error, :unsupported_operation}
    end
  end

  defp validate_value(:is_null, _, nil, _), do: {:ok, nil}
  defp validate_value(:in, _, [], _), do: {:error, :invalid_value}

  defp validate_value(:in, spec, [_ | _] = values, limits) do
    validate_members(values, spec, limits.max_in_values)
  end

  defp validate_value(:in, _, _, _), do: {:error, :invalid_type}

  defp validate_value(:within, _, value, _) when is_binary(value) do
    duration_seconds(value)
  end

  defp validate_value(:within, _, _, _), do: {:error, :invalid_type}

  defp validate_value(op, _, value, limits)
       when op in [:contains, :prefix] and is_binary(value) do
    cond do
      byte_size(value) > limits.max_text_bytes -> {:error, :budget_exceeded}
      not valid_string?(value) or String.trim(value) == "" -> {:error, :invalid_value}
      true -> {:ok, value}
    end
  end

  defp validate_value(_, spec, value, _), do: scalar(spec, value)

  defp validate_members([], _, _), do: {:ok, :validated}
  defp validate_members([_ | _], _, 0), do: {:error, :budget_exceeded}

  defp validate_members([value | tail], spec, remaining) do
    with {:ok, _} <- scalar(spec, value) do
      validate_members(tail, spec, remaining - 1)
    end
  end

  defp validate_members(_, _, _), do: {:error, :invalid_shape}

  defp scalar(%{type: :enum, values: allowed}, value)
       when is_list(allowed) and is_atom(value) and value not in [nil, true, false] do
    if value in allowed, do: {:ok, value}, else: {:error, :invalid_value}
  end

  defp scalar(%{type: :reference, value_type: :integer}, value) when is_integer(value) do
    if value in 1..@max_integer, do: {:ok, value}, else: {:error, :invalid_value}
  end

  defp scalar(%{type: :reference, value_type: :string}, value) when is_binary(value) do
    if valid_string?(value) and value != "", do: {:ok, value}, else: {:error, :invalid_value}
  end

  defp scalar(%{type: :integer}, value) when is_integer(value) do
    if value in @min_integer..@max_integer, do: {:ok, value}, else: {:error, :invalid_value}
  end

  defp scalar(%{type: :float}, value) when is_float(value), do: {:ok, value}
  defp scalar(%{type: :boolean}, value) when is_boolean(value), do: {:ok, value}

  defp scalar(%{type: :utc_datetime}, %DateTime{calendar: Calendar.ISO} = value)
       when is_integer(value.year) and is_integer(value.month) and is_integer(value.day) and
              is_integer(value.hour) and is_integer(value.minute) and is_integer(value.second) and
              is_tuple(value.microsecond) and tuple_size(value.microsecond) == 2 and
              is_integer(elem(value.microsecond, 0)) and is_integer(elem(value.microsecond, 1)) do
    with "Etc/UTC" <- value.time_zone,
         0 <- value.utc_offset,
         0 <- value.std_offset,
         {:ok, _} <- Date.new(value.year, value.month, value.day),
         {:ok, _} <- Time.new(value.hour, value.minute, value.second, value.microsecond) do
      {:ok, value}
    else
      _ -> {:error, :invalid_value}
    end
  end

  defp scalar(_, _), do: {:error, :invalid_type}

  defp valid_string?(value) do
    String.valid?(value) and not String.contains?(value, <<0>>)
  end

  @doc "使用调用方给定的 UTC 锚点计算左闭右开的滚动时间窗口。"
  def window(duration, now) when is_binary(duration) do
    with {:ok, _} <- scalar(%{type: :utc_datetime}, now),
         {:ok, seconds} <- duration_seconds(duration),
         true <- DateTime.to_unix(now) - seconds >= DateTime.to_unix(~U[0000-01-01 00:00:00Z]) do
      {:ok, {DateTime.add(now, -seconds, :second), now}}
    else
      _ -> {:error, :invalid_value}
    end
  end

  def window(_, _), do: {:error, :invalid_value}

  defp duration_seconds(value) when byte_size(value) <= 13 do
    case Regex.run(~r/\A([1-9][0-9]*)([mhd])\z/, value) do
      [_, count, unit] ->
        seconds =
          String.to_integer(count) * Map.fetch!(%{"m" => 60, "h" => 3600, "d" => 86_400}, unit)

        if seconds <= @max_seconds, do: {:ok, seconds}, else: {:error, :invalid_value}

      nil ->
        {:error, :invalid_value}
    end
  end

  defp duration_seconds(_), do: {:error, :invalid_value}
end
