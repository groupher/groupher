defmodule Helper.QueryBuilder.SQL do
  @moduledoc """
  将内部表达式编译为一条附加在授权查询上的 Ecto 谓词。
  领域负责命名 binding、字段映射、统计就绪和实际执行。

      已授权 Ecto.Query + 字段映射 -> Expression.validate -> dynamic -> where
  """

  import Ecto.Query

  alias Ecto.Query.DynamicExpr
  alias Helper.QueryBuilder.{Expression, Text}

  @doc """
  每个字段声明另带 source，可取以下形式。

  - `{:field, binding, column}` 引用已存在的命名 binding。
  - `{:value, dynamic, ecto_type}` 使用领域提供的计算值和参数类型。
  - `{:predicate, fun}` 由领域将操作及值转为 `{:ok, dynamic}` 或错误。

  默认按分页查询约束，拒绝已有排序、limit 和 offset。普通列表显式传
  `mode: :list`。滚动窗口必须提供本次操作固定的 `now`。
  """
  def filter(queryable, tree, fields, limits, opts \\ []) when is_list(opts) do
    query = Ecto.Queryable.to_query(queryable)

    with {:ok, _} <- Expression.validate(tree, fields, limits),
         {:ok, _} <- validate_mode(query, Keyword.get(opts, :mode, :pagi)),
         {:ok, predicate} <- compile(tree, query, fields, Keyword.get(opts, :now)) do
      {:ok, where(query, ^predicate)}
    end
  end

  @doc "在同一授权行上投影多条谓词的真值，保留输入键；不把失配行滤掉。"
  def project_conditions(query, conditions, fields, limits, now) do
    Enum.reduce_while(conditions, {:ok, query}, fn {key, tree}, {:ok, acc} ->
      with {:ok, _} <- Expression.validate(tree, fields, limits),
           {:ok, predicate} <- compile(tree, query, fields, now) do
        {:cont, {:ok, select_merge(acc, ^%{key => predicate})}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp validate_mode(query, :pagi) do
    if query.order_bys == [] and is_nil(query.limit) and is_nil(query.offset) do
      {:ok, :pagi}
    else
      {:error, :invalid_pagination_query}
    end
  end

  defp validate_mode(_, :list), do: {:ok, :list}
  defp validate_mode(_, _), do: {:error, :invalid_mode}

  defp compile({op, children}, query, fields, now) when op in [:and, :or] do
    Enum.reduce_while(children, {:ok, nil}, fn child, {:ok, previous} ->
      case compile(child, query, fields, now) do
        {:ok, current} -> {:cont, {:ok, combine(op, previous, current)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp compile({:not, child}, query, fields, now) do
    with {:ok, predicate} <- compile(child, query, fields, now) do
      {:ok, dynamic(not (^predicate))}
    end
  end

  defp compile({:is_null, field}, query, fields, now) do
    compile_leaf(:is_null, nil, fields[field], query, now)
  end

  defp compile({op, field, value}, query, fields, now) do
    compile_leaf(op, value, fields[field], query, now)
  end

  defp combine(_, nil, current), do: current
  defp combine(:and, left, right), do: dynamic(^left and ^right)
  defp combine(:or, left, right), do: dynamic(^left or ^right)

  defp compile_leaf(op, value, spec, query, now) do
    with {:ok, operand} <- operand(op, value, now),
         {:ok, predicate} <- predicate(spec[:source], op, operand, query) do
      {:ok, dynamic(coalesce(^predicate, false))}
    end
  end

  defp operand(:within, value, now), do: Expression.window(value, now)

  defp operand(op, value, _) when op in [:contains, :prefix], do: Text.pattern(op, value)

  defp operand(_, value, _), do: {:ok, value}

  defp predicate({:predicate, fun}, op, value, _) when is_function(fun, 2) do
    case fun.(op, value) do
      {:ok, %DynamicExpr{}} = result -> result
      {:error, _} = error -> error
      _ -> {:error, :invalid_mapping}
    end
  end

  defp predicate({:field, binding, column}, op, value, query)
       when is_atom(binding) and is_atom(column) do
    with {:ok, ecto_type} <- field_type(query, binding, column) do
      left = dynamic([{^binding, record}], field(record, ^column))
      compare(left, ecto_type, op, value)
    end
  end

  defp predicate({:value, %DynamicExpr{} = left, ecto_type}, op, value, _) do
    compare(left, ecto_type, op, value)
  end

  defp predicate(_, _, _, _), do: {:error, :invalid_mapping}

  defp field_type(query, binding, column) do
    source =
      case Map.fetch(query.aliases, binding) do
        {:ok, 0} -> query.from
        {:ok, index} -> Enum.at(query.joins, index - 1)
        :error -> nil
      end

    case source do
      %{source: {_, schema}} when is_atom(schema) and not is_nil(schema) ->
        if column in schema.__schema__(:fields) do
          {:ok, schema.__schema__(:type, column)}
        else
          {:error, :invalid_mapping}
        end

      _ ->
        {:error, :invalid_mapping}
    end
  end

  defp compare(left, _, :is_null, nil), do: {:ok, dynamic(is_nil(^left))}

  defp compare(left, _, :within, {start, stop}) do
    {:ok,
     dynamic(
       ^left >= type(^start, :utc_datetime_usec) and ^left < type(^stop, :utc_datetime_usec)
     )}
  end

  defp compare(left, _, op, pattern) when op in [:contains, :prefix] do
    {:ok, dynamic(ilike(^left, ^pattern))}
  end

  defp compare(left, ecto_type, :in, values) do
    array_type = {:array, ecto_type}
    right = dynamic(type(^values, ^array_type))
    {:ok, dynamic(^left in ^right)}
  end

  defp compare(left, ecto_type, op, value) do
    # UTC 字段以秒存储时仍须保留参数的微秒精度，避免截断窗口边界。
    param_type = if ecto_type == :utc_datetime, do: :utc_datetime_usec, else: ecto_type
    right = dynamic(type(^value, ^param_type))

    case op do
      :eq -> {:ok, dynamic(^left == ^right)}
      :gt -> {:ok, dynamic(^left > ^right)}
      :gte -> {:ok, dynamic(^left >= ^right)}
      :lt -> {:ok, dynamic(^left < ^right)}
      :lte -> {:ok, dynamic(^left <= ^right)}
    end
  end
end
