defmodule GroupherServer.CMS.Outbox.Workflow.AdminRequest do
  @moduledoc """
  Delivers durable Admin request notices.

      Oban job -> CMS -> Outbox.Workflow -> Messaging -> current inbox
  """

  alias GroupherServer.{CMS, ErrorCat, Messaging}
  alias CMS.Outbox

  @doc "Executes one Admin request notice under Outbox delivery fencing."
  def perform(%Oban.Job{args: %{"event_id" => event_id}} = job) do
    case Outbox.execute(event_id, &Messaging.notify(:community_admin_request, &1),
           on_error: if(job.attempt >= job.max_attempts, do: :fail, else: :classify)
         ) do
      {:ok, _result} ->
        {:ok, :pass}

      {:busy, seconds} ->
        {:snooze, seconds}

      {:snooze, seconds} ->
        {:snooze, seconds}

      {:error, %ErrorCat.Error{namespace: {:cms}, reason: :outbox_delivery_exhausted}} ->
        {:ok, :pass}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def perform(_), do: {:error, invalid_event()}

  defp invalid_event, do: CMS.ErrorCat.invalid_body("invalid admin request outbox event")
end
