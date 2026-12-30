defmodule GroupherServer.Jobs.DocImportReconciliation do
  @moduledoc """
  在独立队列定时核对未终结的导入尝试。CMS 负责查询、状态复核和图片清理。

      Oban -> Jobs.DocImportReconciliation -> CMS.reconcile_doc_imports
  """

  use Oban.Worker,
    queue: :event_hub_isolated,
    max_attempts: 1,
    unique: [period: 60, states: [:available, :scheduled, :executing]]

  @doc """
  由 Oban 每分钟触发一次对账。CMS 核对当前分片内的导入尝试并清理过期暂存图片。

  ## Examples

      GroupherServer.Jobs.DocImportReconciliation.perform(%Oban.Job{args: %{}})

  启用导入派发时返回对账和图片清理结果。停用时返回 `{:ok, :disabled}`。
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}), do: GroupherServer.CMS.reconcile_doc_imports()
end
