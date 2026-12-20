defmodule GroupherServer.CMS.Tickets.FeedbackDelivery do
  @moduledoc """
  Ticket 反馈异步交接的运行入口，使用任务配置指定的数据库并负责失败记录。

      TicketFeedback job -> InteractionIntents.consume -> confirmation or failure
  """

  require Logger

  alias GroupherServer.Observer
  alias GroupherServer.CMS.Tickets.InteractionIntents

  @doc """
  Processes an intent committed in the same transaction as its source change.

  ## Examples

      deliver(%Oban.Job{args: %{"community_id" => 42, "change_id" => 301}})
  """
  def deliver(%Oban.Job{conf: %Oban.Config{} = conf} = job) do
    Oban.Repo.with_dynamic_repo(conf, fn _repo -> execute(job) end)
  end

  def deliver(%Oban.Job{} = job), do: execute(job)

  defp execute(%Oban.Job{args: %{"community_id" => community, "change_id" => id}} = job) do
    Logger.metadata(
      community_id: community,
      job_id: job.id,
      attempt: job.attempt,
      http_request_id: nil
    )

    case InteractionIntents.consume(community, id, %{job_id: job.id, attempt: job.attempt}) do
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
      Observer.record_log(%{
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
      {:error, reason} -> dropped_log(reason_type(reason))
    end
  rescue
    exception -> dropped_log(exception.__struct__)
  end

  defp reason_type(%{__struct__: module}), do: module
  defp reason_type(_reason), do: :write_rejected

  defp dropped_log(reason_type) do
    Logger.warning(
      "Ticket feedback log could not be persisted reason_type=#{inspect(reason_type)}"
    )

    {:ok, :dropped}
  end

  defp fail(%Oban.Job{attempt: attempt, max_attempts: max}, _id, reason) when attempt < max do
    {:error, reason}
  end

  defp fail(_job, id, reason) do
    case InteractionIntents.failed(id) do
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
