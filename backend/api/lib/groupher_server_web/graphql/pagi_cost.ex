defmodule GroupherServerWeb.GraphQL.PagiCost do
  @moduledoc """
  纯函数估算分页字段的复杂度。Absinthe 传入已解析的参数与选择集分数。

  标准分页复用已知的执行默认值，无法判断或显式大小无效时采用平台硬上限。
  独立 Offset 参数使用执行方的页大小规则。OneOf 和 Pagi 仍各自校验业务输入。

      Absinthe arguments + child complexity -> page size -> weighted field cost
  """

  alias GroupherServer.Pagi

  @doc "用标准分页默认值估算普通字段的复杂度。"
  @spec calculate(map(), non_neg_integer()) :: pos_integer()
  def calculate(args, child_complexity) do
    default_size = Pagi.platform_default_size()
    calculate(args, child_complexity, default_size, default_size)
  end

  @doc "分别绑定缺省分页和缺省分支大小。未知时传入 nil，按平台硬上限估算。"
  @spec with_defaults(pos_integer() | nil, pos_integer() | nil) ::
          (map(), non_neg_integer() -> pos_integer())
  def with_defaults(omitted_size, branch_size) do
    &calculate(&1, &2, omitted_size, branch_size)
  end

  @doc "为使用独立 Offset 参数的字段绑定实际执行方的纯页大小规则。"
  @spec for_offset((map() | nil -> pos_integer())) ::
          (map(), non_neg_integer() -> pos_integer())
  def for_offset(page_size) do
    fn args, child_complexity ->
      weighted_cost(page_size.(Map.get(args, :pagi)), child_complexity)
    end
  end

  defp calculate(args, child_complexity, omitted_size, branch_size) do
    hard_max = Pagi.platform_hard_max()
    size = requested_size(Map.get(args, :pagi), omitted_size, branch_size)

    estimated_size =
      if is_integer(size) and size >= 1 and size <= hard_max do
        size
      else
        hard_max
      end

    weighted_cost(estimated_size, child_complexity)
  end

  defp weighted_cost(size, child_complexity), do: 1 + size * max(child_complexity, 1)

  defp requested_size(nil, omitted_size, _branch_size), do: omitted_size

  defp requested_size(%{offset: offset} = pagi, _omitted_size, branch_size)
       when map_size(pagi) == 1 and is_map(offset) do
    Map.get(offset, :size, branch_size)
  end

  defp requested_size(%{cursor: cursor} = pagi, _omitted_size, branch_size)
       when map_size(pagi) == 1 and is_map(cursor) do
    Map.get(cursor, :first, branch_size)
  end

  defp requested_size(_input, _omitted_size, _branch_size), do: nil
end
