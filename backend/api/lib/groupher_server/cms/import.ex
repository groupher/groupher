defmodule GroupherServer.CMS.Import do
  @moduledoc """
  导入业务的内部查询入口。用户操作和 Worker 回调经 CMS.Import.Entry 校验。

      资源维护 -> Import.active_community_ids -> Query 查询活动任务
  """

  @doc "返回仍有活动导入任务的社区。"
  defdelegate active_community_ids(), to: __MODULE__.Query
end
