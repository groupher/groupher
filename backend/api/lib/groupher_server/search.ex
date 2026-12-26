defmodule GroupherServer.Search do
  @moduledoc """
  检索入口的查询准备。分页配置由可信产品入口决定。

      产品入口 -> Search.prepare_pagination -> Pagi -> 领域查询或索引候选
  """

  alias __MODULE__.Pagination

  @doc "按可信入口解析分页输入，索引全文在读取候选前完成 Cursor 校验。"
  defdelegate prepare_pagination(entry, input), to: Pagination, as: :prepare
end
