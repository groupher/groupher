defmodule Helper.QueryBuilder.Text do
  @moduledoc """
  为 PostgreSQL ILIKE 构造字面量模式。普通列表由入口决定空词策略。

      字面量 -> 转义 -> 绑定参数 -> 授权范围内的字段匹配
  """

  import Ecto.Query

  @doc "按顺序转义反斜杠、百分号、下划线，再添加匹配范围。"
  def pattern(op, value) when op in [:contains, :prefix] and is_binary(value) do
    if String.valid?(value) and not String.contains?(value, <<0>>) do
      escaped =
        value
        |> String.replace("\\", "\\\\")
        |> String.replace("%", "\\%")
        |> String.replace("_", "\\_")

      prefix = if op == :contains, do: "%", else: ""
      {:ok, prefix <> escaped <> "%"}
    else
      {:error, :invalid_value}
    end
  end

  def pattern(_, _), do: {:error, :invalid_value}

  @doc "在调用方声明的根字段上做任一中段匹配，保留已有过滤条件。"
  def contains_any(query, [_ | _] = fields, value) do
    case pattern(:contains, value) do
      {:ok, pattern} ->
        predicate =
          Enum.reduce(fields, dynamic(false), fn column, previous ->
            dynamic([row], ^previous or ilike(field(row, ^column), ^pattern))
          end)

        {:ok, where(query, ^predicate)}

      {:error, _} = error ->
        error
    end
  end

  def contains_any(_, _, _), do: {:error, :invalid_mapping}
end
