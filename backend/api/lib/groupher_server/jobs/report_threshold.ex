defmodule GroupherServer.Jobs.ReportThreshold do
  @moduledoc """
  消费已提交的举报，按当前内容版本和处理项状态评估审核阈值。

      Oban job -> AlertWall.evaluate_report_threshold/1 -> CMS review decision
  """

  use Oban.Worker, queue: :cms_review, max_attempts: 8

  @doc """
  执行一次已提交举报的审核任务。

  ## Examples

      ReportThreshold.perform(%Oban.Job{args: %{"report_id" => 42}})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"report_id" => report_id}}) do
    GroupherServer.AlertWall.evaluate_report_threshold(report_id)
  end
end
