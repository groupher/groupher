defmodule GroupherServer.CMS.Outbox.InteractionDispatcher do
  @moduledoc """
  批量交接 Interaction 源事件及持久消费者工作。源确认和全部待办在同一事务内提交。

      InteractionEvent -> Dispatcher -> ConsumerTodo / ConsumerProgress
  """

  use GenServer
  require Logger
  import Ecto.Query

  alias GroupherServer.{Analysis, CMS, Jobs, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Interactions.{MemberPreviews, Projection.AsyncStats}
  alias CMS.Outbox.InteractionProgress

  @batch_size 500
  @poll_ms 200
  @preview_consumer "preview"

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Repo.put_dynamic_repo(GroupherServer.InteractionRepo)
    send(self(), :dispatch)
    send(self(), :ticket_recover)
    Process.send_after(self(), :search_reconcile, 30_000)
    Process.send_after(self(), :retention, 60_000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:dispatch, state) do
    now = DateTime.utc_now(:second)

    if Repo.exists?(
         from(e in InteractionEvent, where: e.wakeup_pending and e.available_at <= ^now)
       ) do
      case Jobs.interaction_dispatch() do
        {:ok, _} -> {:ok, :scheduled}
        {:error, reason} -> Logger.error("Interaction batch wakeup failed: #{inspect(reason)}")
      end
    end

    if AsyncStats.pending?() do
      schedule_consumer(:stats)
    end

    if MemberPreviews.pending?() do
      schedule_consumer(:preview)
    end

    for role <- [:analysis, :ticket, :achievement, :notification] do
      if CMS.Outbox.InteractionQueue.pending?(Atom.to_string(role)) or
           (role == :analysis and Analysis.interaction_repair_pending?()) do
        schedule_consumer(role)
      end
    end

    for role <- [:search, :cache, :ticket_repair] do
      if publication_pending?(Atom.to_string(role)) do
        schedule_consumer(role)
      end
    end

    Process.send_after(self(), :dispatch, @poll_ms)
    {:noreply, state}
  end

  @impl true
  def handle_info(:ticket_recover, state) do
    case CMS.Tickets.InteractionIntents.recover_wakeups() do
      {:ok, _} -> :pass
      {:error, reason} -> Logger.error("Ticket feedback recovery failed: #{inspect(reason)}")
    end

    Process.send_after(self(), :ticket_recover, 5_000)
    {:noreply, state}
  end

  @impl true
  def handle_info(:search_reconcile, state) do
    CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()
    Process.send_after(self(), :search_reconcile, 30_000)
    {:noreply, state}
  end

  @impl true
  def handle_info(:retention, state) do
    if CMS.Outbox.InteractionRetention.enabled?(), do: schedule_consumer(:retention)
    Process.send_after(self(), :retention, 60_000)
    {:noreply, state}
  end

  defp publication_pending?(consumer) do
    now = DateTime.utc_now(:second)

    Repo.exists?(
      from(p in ConsumerProgress,
        where:
          p.consumer == ^consumer and
            ((p.status == :pending and p.requested > p.applied and p.available_at <= ^now) or
               (p.status == :claimed and p.lease_until <= ^now))
      )
    )
  end

  defp schedule_consumer(role) do
    case Jobs.interaction_consume(role) do
      {:ok, _} ->
        {:ok, :scheduled}

      {:error, reason} ->
        Logger.error("Interaction consumer wakeup failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @doc "执行 Oban 唤醒，使用独立互动连接池。"
  def run_background do
    previous = Repo.put_dynamic_repo(GroupherServer.InteractionRepo)

    try do
      dispatch()
    after
      Repo.put_dynamic_repo(previous)
    end
  end

  @doc "领取有界源事件集合并原子登记全部订阅者。"
  def dispatch do
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)

      events =
        Repo.all(
          from(e in InteractionEvent,
            where: e.wakeup_pending and e.available_at <= ^now,
            order_by: [asc: e.available_at, asc: e.id],
            limit: @batch_size,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      with {:ok, :registered} <- register_events(events, now) do
        acknowledge(events)
      end
    end)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, error}
  end

  defp register_events([], _now), do: {:ok, :registered}

  defp register_events(events, now) do
    {todos, supported} = subscriptions(events, now)

    with {:ok, :registered} <- register_todos(todos),
         {:ok, :registered} <- register_targets(supported, now) do
      terminate_dispatched_stats(events, now)
      {:ok, :registered}
    end
  end

  defp terminate_dispatched_stats(events, now) do
    ids = Enum.map(events, & &1.id)

    Repo.update_all(
      from(t in ConsumerTodo,
        join: p in ConsumerProgress,
        on:
          p.consumer == t.consumer and p.target_type == t.target_type and
            p.target_ref == t.target_ref and p.type == t.type and p.emotion == t.emotion and
            p.scope_ref == t.scope_ref,
        where:
          t.event_id in ^ids and t.consumer == "stats" and t.status == :pending and
            p.status == :terminated
      ),
      set: [status: :terminated, completed_at: now, updated_at: now]
    )
  end

  defp subscriptions(events, now) do
    Enum.reduce(events, {[], []}, fn event, {rows, supported} ->
      case consumers(event) do
        {:ok, consumers} ->
          {Enum.map(consumers, &todo(event, &1, now)) ++ rows, [event | supported]}

        {:error, _reason} ->
          failed =
            Map.merge(todo(event, "dispatch_failure", now), %{
              status: :failed,
              attempts: 1,
              generation: 1,
              failure_reason: "unsupported_interaction_source"
            })

          {[failed | rows], supported}
      end
    end)
  end

  defp consumers(%InteractionEvent{
         target_type: :article,
         type: :upvote,
         action: action,
         article_thread: thread
       }) do
    roles = ["stats", "analysis"]
    roles = if thread == "post", do: ["ticket" | roles], else: roles
    roles = if action == :add, do: ["achievement", "notification" | roles], else: roles
    {:ok, roles}
  end

  defp consumers(%InteractionEvent{target_type: :article, type: :emotion, article_thread: thread}) do
    roles = ["stats", "analysis"]
    {:ok, if(thread == "post", do: ["ticket" | roles], else: roles)}
  end

  defp consumers(%InteractionEvent{target_type: :article, type: :collect}) do
    {:ok, ["stats", "analysis", "achievement", "notification"]}
  end

  defp consumers(%InteractionEvent{target_type: :comment, type: type, action: action})
       when type in [:upvote, :emotion] do
    {:ok, if(action == :add, do: ["stats", "ticket", "notification"], else: ["stats", "ticket"])}
  end

  defp consumers(event), do: {:error, {:unsupported_interaction_source, event.id}}

  defp todo(event, consumer, now) do
    %{
      event_id: event.id,
      consumer: consumer,
      subitem_ref: "event",
      partition: 0,
      target_type: Atom.to_string(event.target_type),
      target_ref: event.stable_target_ref,
      type: Atom.to_string(event.type),
      emotion: event.emotion,
      scope_ref: "stable",
      available_at: now,
      inserted_at: now,
      updated_at: now
    }
  end

  defp register_todos(rows) do
    ordered =
      Enum.sort_by(
        rows,
        &{&1.consumer, &1.partition, &1.target_ref, &1.type, &1.emotion, &1.event_id}
      )

    case Repo.insert_all(ConsumerTodo, ordered) do
      {count, _} when count == length(rows) -> {:ok, :registered}
      _ -> {:error, :interaction_todo_registration_incomplete}
    end
  end

  defp register_targets([], _now), do: {:ok, :registered}

  defp register_targets(events, now) do
    rows =
      events
      |> Enum.group_by(
        &{Atom.to_string(&1.target_type), &1.stable_target_ref, Atom.to_string(&1.type),
         &1.emotion}
      )
      |> Enum.flat_map(fn {{target_type, target_ref, type, emotion}, grouped} ->
        oldest = Enum.min_by(grouped, & &1.occurred_at, DateTime).occurred_at

        for consumer <- [@preview_consumer, "stats"] do
          %{
            consumer: consumer,
            target_type: target_type,
            target_ref: target_ref,
            type: type,
            emotion: emotion,
            scope_ref: "stable",
            requested: 1,
            oldest_pending_at: oldest,
            available_at: now,
            inserted_at: now,
            updated_at: now
          }
        end
      end)
      |> Enum.sort_by(&{&1.consumer, &1.target_type, &1.target_ref, &1.type, &1.emotion})

    conflict =
      from(p in ConsumerProgress,
        update: [
          set: [
            requested: p.requested + 1,
            applied:
              fragment(
                "CASE WHEN ? = 'terminated' THEN ? + 1 ELSE ? END",
                p.status,
                p.requested,
                p.applied
              ),
            oldest_pending_at:
              fragment(
                "CASE WHEN ? = 'terminated' THEN NULL WHEN ? = ? THEN EXCLUDED.oldest_pending_at ELSE LEAST(?, EXCLUDED.oldest_pending_at) END",
                p.status,
                p.requested,
                p.applied,
                p.oldest_pending_at
              ),
            updated_at: ^now
          ]
        ]
      )

    case Repo.insert_all(ConsumerProgress, rows,
           conflict_target: [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref],
           on_conflict: conflict,
           returning: [:consumer, :target_type, :target_ref, :type, :emotion, :requested, :status]
         ) do
      {count, targets} when count == length(rows) ->
        previews = Enum.filter(targets, &(&1.consumer == @preview_consumer))

        InteractionProgress.request_preview_cache(
          Enum.map(previews, &Map.from_struct/1),
          :pending,
          now
        )

      _ ->
        {:error, :interaction_target_registration_incomplete}
    end
  end

  defp acknowledge([]), do: {:ok, 0}

  defp acknowledge(events) do
    ids = Enum.map(events, & &1.id)

    case Repo.update_all(from(e in InteractionEvent, where: e.id in ^ids and e.wakeup_pending),
           set: [wakeup_pending: false]
         ) do
      {count, _} when count == length(ids) -> {:ok, count}
      _ -> {:error, :interaction_source_confirmation_incomplete}
    end
  end
end
