defmodule GroupherServer.Jobs.TicketFeedback do
  @moduledoc """
  Publishes committed Ticket feedback changes from the snapshot queue.

      Committed change -> Oban -> feedback projection transaction
  """
  use Oban.Worker, queue: :ticket_feedback, max_attempts: 8

  require Logger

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

  defp fail(%Oban.Job{attempt: attempt, max_attempts: max}, _id, reason) when attempt < max do
    {:error, reason}
  end

  defp fail(_job, id, reason) do
    case CMS.mark_ticket_feedback_failed(id) do
      {:ok, _} -> {:error, reason}
      {:error, marker_error} -> retry_failure_marker(id, reason, marker_error)
    end
  rescue
    exception -> retry_failure_marker(id, reason, Exception.message(exception))
  end

  defp retry_failure_marker(id, reason, marker_error) do
    Logger.warning(
      "Ticket feedback failure marker could not be persisted " <>
        "change_id=#{id} consume_error=#{inspect(reason)} marker_error=#{inspect(marker_error)}"
    )

    {:snooze, 30}
  end
end
