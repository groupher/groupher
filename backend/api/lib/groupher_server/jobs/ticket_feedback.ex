defmodule GroupherServer.Jobs.TicketFeedback do
  @moduledoc """
  Publishes committed Ticket feedback changes from the snapshot queue.

      Committed change -> Oban -> feedback projection transaction
  """
  use Oban.Worker, queue: :ticket_feedback, max_attempts: 8

  alias GroupherServer.CMS

  @doc """
  Processes an intent committed in the same transaction as its source change.

  ## Examples

      perform(%Oban.Job{args: %{"community_id" => 42, "change_id" => 301}})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"community_id" => community, "change_id" => id}} = job) do
    case CMS.consume_ticket_feedback(community, id) do
      {:ok, :pass} = done -> done
      {:ok, :more} -> {:snooze, 1}
      {:error, reason} -> fail(job, id, reason)
    end
  rescue
    exception -> fail(job, job.args["change_id"], Exception.message(exception))
  end

  defp fail(job, id, reason) do
    if job.attempt >= job.max_attempts, do: CMS.mark_ticket_feedback_failed(id)
    {:error, reason}
  end
end
