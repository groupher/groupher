defmodule GroupherServer.CMS.Outbox.Directed do
  @moduledoc """
  在领域事务内核对同一意图和任务。仅用于已签认的定向交接。

      原业务键 -> 原 Outbox 行及可发现任务 -> 领域复核
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Jobs, Repo}
  alias CMS.Outbox.Event

  @doc "登记现有领域意图，缺失唤醒时必须补齐。"
  def register(event, attrs) do
    with true <- event.operation_ref == attrs.operation_ref and event.data == attrs.data,
         {:ok, :registered} <- schedule(event) do
      {:ok, event}
    else
      false -> {:error, :handoff_unverified}
      error -> error
    end
  end

  @doc "按原业务键锁定待执行意图，拒绝已变更的操作或缺失任务。"
  def verify(attrs) do
    query =
      from(e in Event,
        where:
          e.event == ^attrs.event and e.resource_type == ^attrs.resource_type and
            e.resource_id == ^to_string(attrs.resource_id) and e.dedupe_key == ^attrs.dedupe_key,
        lock: "FOR UPDATE"
      )

    with true <- Repo.in_transaction?(),
         %Event{status: :waiting, wakeup_pending: false} = event <- Repo.one(query),
         true <- event.operation_ref == attrs.operation_ref and event.data == attrs.data,
         {:ok, :pass} <- CMS.Outbox.validate_event_contract(event),
         true <- Jobs.directed_registered?(attrs.worker, event.id) do
      {:ok, event}
    else
      _ -> {:error, :handoff_unverified}
    end
  end

  defp schedule(%Event{status: :waiting, wakeup_pending: false} = event) do
    with {:ok, worker} <- CMS.Outbox.WorkerRegistry.worker_for(event.worker) do
      if Jobs.directed_registered?(worker, event.id) do
        {:ok, :registered}
      else
        case Jobs.require_directed_delivery(worker, event.id) do
          {:ok, _} -> {:ok, :registered}
          error -> error
        end
      end
    else
      _ -> {:error, :handoff_unverified}
    end
  end

  defp schedule(_), do: {:error, :handoff_unverified}
end
