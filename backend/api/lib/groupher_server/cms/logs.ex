defmodule GroupherServer.CMS.Logs do
  @moduledoc """
  CMS Ticket 投影的诊断记录入口。

      Ticket projection -> CMS batch formatting -> Observer
  """

  @doc "在确认事务内保存 Ticket 批次与输入关联。"
  defdelegate record_batch(community_id, changes, context, phase, duration_ms),
    to: __MODULE__.BatchEvents,
    as: :record
end
