defmodule GroupherServer.EventHub.WorkItems do
  @moduledoc """
  逐项工作登记与领取边界。

      Event -> listener_key / item_key -> WorkItem
  """

  import Ecto.Query

  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Lease, Model}

  @doc "在来源交接事务内批量登记已校验的子项。"
  def register(event_id, listener_key, item_keys, now) do
    identities = Enum.map(item_keys, &{listener_key, event_id, &1})

    with {:ok, _} <- register_many(identities, now) do
      {:ok, %{"items" => item_keys}}
    end
  end

  @doc false
  def register_many([], _), do: {:ok, 0}

  def register_many(identities, now) do
    rows =
      for {listener, event, key} <- Enum.sort(identities) do
        %{
          id: Ecto.UUID.generate(),
          event_id: event,
          listener_key: listener,
          item_key: key,
          available_at: now,
          inserted_at: now,
          updated_at: now
        }
      end

    case Repo.insert_all(Model.WorkItem, rows,
           conflict_target: [:listener_key, :event_id, :item_key],
           on_conflict: :nothing
         ) do
      {count, _} when count == length(rows) -> {:ok, count}
      _ -> {:error, :incomplete_registration}
    end
  end

  @doc "只领取指定工作，批量调度留给执行层。"
  def claim(id) do
    Lease.claim(Model.WorkItem, id)
  end

  @doc "确认与领域结果同事务提交。"
  def confirm(id, generation) do
    query =
      from(w in Model.WorkItem,
        update: [set: [completed_at: fragment("date_trunc('second', clock_timestamp())")]]
      )

    Lease.finish(query, id, generation, set: [status: :completed, last_error_code: nil])
  end

  @doc "按当前领取记录失败或退避。"
  def fail(id, generation, reason, delay) do
    Lease.fail(Model.WorkItem, id, generation, reason, delay)
  end
end
