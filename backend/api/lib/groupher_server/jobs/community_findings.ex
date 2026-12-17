defmodule GroupherServer.Jobs.CommunityFindings do
  @moduledoc """
  定期复核社区 Command 与 Ticket 诊断，并在任务层协调 Receipt 批量读取。

      Oban cron -> community scope pages -> Observer detectors
  """

  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: 300, states: :incomplete]

  alias GroupherServer.{CMS, Observer}

  @doc """
  逐页调度待检测的社区，各社区与检测器独立提交。

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = DateTime.utc_now(:second)
    scan(0, now, {:ok, :pass})
  end

  defp scan(after_id, now, outcome) do
    with {:ok, community_ids} <- Observer.findings_community_page(after_id, 50, now) do
      case community_ids do
        [] ->
          outcome

        ids ->
          next_outcome =
            Enum.reduce(ids, outcome, fn id, result ->
              command_result =
                Observer.finding_scan({:community, id}, :command_pending, %{
                  until: now,
                  receipt_outcomes: &CMS.command_receipt_outcomes/2
                })

              ticket_result =
                Observer.finding_scan({:community, id}, :ticket_projection_failure, %{until: now})

              failed_result([result, command_result, ticket_result])
            end)

          scan(List.last(ids), now, next_outcome)
      end
    end
  end

  defp failed_result(results) do
    Enum.find(results, {:ok, :pass}, &match?({:error, _}, &1))
  end
end
