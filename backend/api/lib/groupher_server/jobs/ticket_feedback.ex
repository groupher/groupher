defmodule GroupherServer.Jobs.TicketFeedback do
  @moduledoc """
  Publishes committed Ticket feedback changes from the snapshot queue.

      Committed change -> Oban -> feedback projection transaction
  """
  use Oban.Worker, queue: :ticket_feedback, max_attempts: 8

  require Logger

  alias GroupherServer.{CMS, Observer}

  @doc """
  Processes an intent committed in the same transaction as its source change.

  ## Examples

      perform(%Oban.Job{args: %{"community_id" => 42, "change_id" => 301}})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"community_id" => community, "change_id" => id}} = job) do
    Logger.metadata(
      community_id: community,
      job_id: job.id,
      attempt: job.attempt,
      http_request_id: nil
    )

    case CMS.consume_ticket_feedback(community, id, %{job_id: job.id, attempt: job.attempt}) do
      {:ok, :pass} = done -> done
      {:ok, :more} -> {:snooze, 1}
      {:error, reason} -> fail(job, id, reason)
    end
  rescue
    exception ->
      record_failure(job)
      fail(job, job.args["change_id"], Exception.message(exception))
  after
    Logger.metadata(community_id: nil, job_id: nil, attempt: nil)
  end

  defp record_failure(job) do
    result =
      Observer.diagnostic_record(%{
        event_id: Ecto.UUID.generate(),
        community_id: job.args["community_id"],
        component: "ticket_projection",
        event: "ticket_projection.failed",
        level: "error",
        outcome: "failed",
        phase: "failed",
        job_id: job.id,
        attempt: job.attempt,
        error_code: "projection_failed"
      })

    case result do
      {:ok, event} -> {:ok, event}
      {:error, reason} -> dropped_diagnostic(reason_type(reason))
    end
  rescue
    exception -> dropped_diagnostic(exception.__struct__)
  end

  defp reason_type(%{__struct__: module}), do: module
  defp reason_type(_reason), do: :write_rejected

  defp dropped_diagnostic(reason_type) do
    Logger.warning(
      "Ticket feedback diagnostic event could not be persisted reason_type=#{inspect(reason_type)}"
    )

    {:ok, :dropped}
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
