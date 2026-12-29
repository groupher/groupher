defmodule GroupherServer.Search.Filter do
  @moduledoc """
  将外部字段、操作和变量映射到领域白名单，校验每个有效组合的完整条件。

      保存树 -> 身份绑定 -> Q1 -> 按社区及类型收缩范围
  """

  alias GroupherServer.Search
  alias Search.Query
  alias Helper.QueryBuilder.Expression

  @doc "无条件分支省略 Q1。"
  def bind(nil, _, _), do: {:ok, nil}

  def bind(filter, fields, actor) do
    with {:ok, tree} <- tree(filter, fields, actor),
         {:ok, tree} <- Expression.validate(tree, fields, Query.limits()) do
      {:ok, tree}
    else
      {:error, reason} when reason in [:budget_exceeded, :identity_required] -> {:error, reason}
      _ -> {:error, :invalid_filter}
    end
  end

  defp tree(%{"not" => child}, fields, actor) do
    with {:ok, node} <- tree(child, fields, actor), do: {:ok, {:not, node}}
  end

  defp tree(%{"and" => children}, fields, actor), do: logical(:and, children, fields, actor)
  defp tree(%{"or" => children}, fields, actor), do: logical(:or, children, fields, actor)

  defp tree(%{"field" => name, "op" => operation} = leaf, fields, actor) do
    with {field, spec} <- Enum.find(fields, fn {key, _} -> Atom.to_string(key) == name end),
         op when not is_nil(op) <- Enum.find(spec.ops, &(Atom.to_string(&1) == operation)) do
      case op do
        :is_null ->
          {:ok, {:is_null, field}}

        :in ->
          with {:ok, values} <- map_values(leaf["value"], &scalar(&1, spec, actor)) do
            {:ok, {:in, field, Enum.sort(Enum.uniq(values))}}
          end

        _ ->
          with {:ok, value} <- scalar(leaf["value"], spec, actor), do: {:ok, {op, field, value}}
      end
    else
      _ -> {:error, :invalid_filter}
    end
  end

  defp logical(op, children, fields, actor) do
    with {:ok, nodes} <- map_values(children, &tree(&1, fields, actor)), do: {:ok, {op, nodes}}
  end

  defp map_values(values, fun) do
    Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
      case fun.(value) do
        {:ok, result} -> {:cont, {:ok, [result | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp scalar(%{"var" => "me"}, %{type: :reference, me: true}, nil) do
    {:error, :identity_required}
  end

  defp scalar(%{"var" => "me"}, %{type: :reference, me: true}, actor), do: {:ok, actor}

  defp scalar(value, %{type: :enum, values: values}, _) do
    {:ok, Enum.find(values, &(Atom.to_string(&1) == value))}
  end

  defp scalar(value, %{type: :utc_datetime}, _) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, time, 0} -> {:ok, time}
      _ -> {:ok, value}
    end
  end

  defp scalar(value, _, _), do: {:ok, value}

  @doc "已知类型用于收缩范围。其他谓词保持未知，不能因 NOT 反转未知而放宽条件。"
  def possible?(tree, selectors), do: truth(tree, selectors) != false

  defp truth({:not, child}, selectors) do
    case truth(child, selectors) do
      :unknown -> :unknown
      result -> not result
    end
  end

  defp truth({op, children}, selectors) when op in [:and, :or] do
    decisive = op == :or
    values = Enum.map(children, &truth(&1, selectors))

    cond do
      decisive in values -> decisive
      :unknown in values -> :unknown
      true -> not decisive
    end
  end

  defp truth({:eq, field, value}, selectors) when is_map_key(selectors, field) do
    selectors[field] == value
  end

  defp truth({:in, field, values}, selectors) when is_map_key(selectors, field) do
    selectors[field] in values
  end

  defp truth(_, _), do: :unknown

  @doc "未知字段和操作即使处于 OR 或 NOT 内也必须整单拒绝。"
  def supported?(nil, _), do: true
  def supported?({:not, child}, fields), do: supported?(child, fields)

  def supported?({op, children}, fields) when op in [:and, :or] do
    Enum.all?(children, &supported?(&1, fields))
  end

  def supported?({op, field}, fields), do: op in Map.get(fields, field, [])
  def supported?({op, field, _}, fields), do: op in Map.get(fields, field, [])
end
