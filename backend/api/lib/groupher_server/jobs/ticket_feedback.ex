defmodule GroupherServer.Jobs.TicketFeedback do
  @moduledoc """
  Publishes committed Ticket feedback changes from the snapshot queue.

      Committed change -> Oban -> feedback projection transaction
  """
  use Oban.Worker,
    queue: :ticket_feedback,
    max_attempts: 8,
    unique: [period: :infinity, fields: [:worker, :args], states: :incomplete]

  @doc """
  执行已经持久登记的 Ticket 反馈任务。

  ## Examples

      TicketFeedback.perform(%Oban.Job{args: %{"community_id" => 42, "change_id" => 301}})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{} = job), do: GroupherServer.CMS.deliver_ticket_feedback(job)
end
