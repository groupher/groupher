defmodule GroupherServer.CMS.Outbox.InteractionDispatcher do
  @moduledoc """
  批量交接 Interaction 源事件及持久消费者工作。源确认和全部待办在同一事务内提交。

      InteractionEvent -> Dispatcher -> ConsumerTodo / ConsumerProgress

  搜索补扫默认每 30 秒调度。状态记录周期与最近计时器引用；生产路径不主动取消计时器。
  """

  use GenServer
  require Logger
  import Ecto.Query

  alias GroupherServer.{Analysis, CMS, Jobs, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Interactions.Projection.AsyncStats

  alias CMS.Outbox.{
    InteractionProgress,
    InteractionProtocol,
    InteractionQueue,
    InteractionRoutes,
    PollInterval
  }

  @batch_size 500
  @poll_ms 200
  @preview_consumer "preview"
  @roles ~w(dispatch stats preview analysis ticket achievement notification search cache ticket_repair)a

  defstruct empty_delay: @poll_ms,
            search_reconcile_ms: 30_000,
            search_reconcile_timer: nil

  @doc false
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Repo.put_dynamic_repo(GroupherServer.InteractionRepo)
    send(self(), :dispatch)
    send(self(), :ticket_recover)
    state = schedule_search_reconcile(%__MODULE__{})
    Process.send_after(self(), :retention, 60_000)
    {:ok, state}
  end

  @impl true
  def handle_info(:dispatch, %__MODULE__{empty_delay: empty_delay} = state) do
    roles = Repo.all(poll_query(DateTime.utc_now(:second)))

    {delay, next_empty_delay} =
      if roles == [] do
        {empty_delay, PollInterval.next_empty(empty_delay)}
      else
        {@poll_ms, @poll_ms}
      end

    Process.send_after(self(), :dispatch, delay)

    for role <- @roles, {Atom.to_string(role), "ready"} in roles do
      schedule_role(role)
    end

    {:noreply, %{state | empty_delay: next_empty_delay}}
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
  def handle_info(:search_reconcile, %__MODULE__{} = state) do
    CMS.Interactions.Consumers.Publications.enqueue_due_reconciliations()
    {:noreply, schedule_search_reconcile(state)}
  end

  @impl true
  def handle_info(:retention, state) do
    if CMS.Outbox.InteractionRetention.enabled?(), do: schedule_consumer(:retention)
    Process.send_after(self(), :retention, 60_000)
    {:noreply, state}
  end

  defp schedule_search_reconcile(state) do
    timer = Process.send_after(self(), :search_reconcile, state.search_reconcile_ms)
    %{state | search_reconcile_timer: timer}
  end

  @doc "在同一快照中读取可唤醒和已调度角色。活跃任务结束后可能仍有积压，期间保持基础轮询。"
  def poll_query(now) do
    scheduled = from(r in "scheduled_roles", select: r.consumer)
    ready = ready_roles_query(now, scheduled)
    active = from(r in "scheduled_roles", select: {r.consumer, "scheduled"})

    from(r in subquery(ready), select: {r.consumer, "ready"}, union_all: ^active)
    |> with_cte("scheduled_roles", as: ^scheduled_roles_query(now))
  end

  defp ready_roles_query(now, scheduled) do
    roles = Enum.map(@roles, &%{consumer: Atom.to_string(&1)})
    # 独立的常量消费者探针让 PostgreSQL 可以按 consumer 选择索引，
    # 避免单角色积压时为其他角色反复扫描同一批 Todo。
    ticket = InteractionQueue.ready_todo_query("ticket", now)
    achievement = InteractionQueue.ready_todo_query("achievement", now)
    notification = InteractionQueue.ready_todo_query("notification", now)
    analysis_todos = InteractionQueue.ready_todo_query("analysis", now)
    publications = publication_query(now)
    analysis = Analysis.interaction_repair_query()
    stats = InteractionQueue.targets_query("stats", 1, now)
    repairs = AsyncStats.repairs_query(now)

    events =
      from(e in InteractionEvent, where: e.wakeup_pending and e.available_at <= ^now)

    from(r in values(roles, %{consumer: :string}),
      as: :role,
      where: r.consumer not in subquery(scheduled),
      where:
        (r.consumer == "dispatch" and exists(subquery(events))) or
          (r.consumer == "stats" and (exists(subquery(stats)) or exists(subquery(repairs)))) or
          (r.consumer == "analysis" and
             (exists(subquery(analysis_todos)) or exists(subquery(analysis)))) or
          (r.consumer == "ticket" and exists(subquery(ticket))) or
          (r.consumer == "achievement" and exists(subquery(achievement))) or
          (r.consumer == "notification" and exists(subquery(notification))) or
          (r.consumer in ["preview", "search", "cache", "ticket_repair"] and
             exists(subquery(publications))),
      select: r.consumer
    )
  end

  defp publication_query(now) do
    from(p in ConsumerProgress,
      where:
        p.consumer == parent_as(:role).consumer and
          ((p.status == :pending and p.requested > p.applied and p.available_at <= ^now) or
             (p.status == :claimed and p.lease_until <= ^now))
    )
  end

  defp schedule_role(:dispatch) do
    case Jobs.interaction_dispatch() do
      {:ok, _} -> {:ok, :scheduled}
      {:error, reason} -> Logger.error("Interaction batch wakeup failed: #{inspect(reason)}")
    end
  end

  defp schedule_role(role), do: schedule_consumer(role)

  # Oban's unique insert remains the atomic guard. Skip repeated work while a
  # job is inside the same uniqueness window; older retryable jobs retain the
  # existing ability to acquire a new wakeup.
  defp scheduled_roles_query(now) do
    cutoff = DateTime.add(now, -60, :second)

    workers =
      Enum.map([Jobs.InteractionDispatch, Jobs.InteractionConsume], &Oban.Worker.to_string/1)

    from(j in Oban.Job,
      where:
        j.worker in ^workers and j.inserted_at > ^cutoff and
          fragment(
            "? IN ('interaction_dispatch','interaction_stats','interaction_preview','interaction_effects')",
            j.queue
          ) and
          fragment("? IN ('available','scheduled','executing','retryable')", j.state),
      select: %{consumer: fragment("COALESCE(?->>'role', 'dispatch')", j.args)}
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
      case dispatch() do
        {:ok, count} = result when count > 0 ->
          wake_publications()
          result

        result ->
          result
      end
    after
      Repo.put_dynamic_repo(previous)
    end
  end

  # Source acknowledgement committed. The periodic scanner also independently
  # discovers these generations if this wakeup fails or the worker exits.
  defp wake_publications do
    scheduled = Repo.all(scheduled_roles_query(DateTime.utc_now(:second)))

    for role <- [:stats, :preview], %{consumer: Atom.to_string(role)} not in scheduled do
      schedule_consumer(role)
    end
  end

  @doc "领取有界源事件集合并原子登记全部订阅者。"
  def dispatch do
    case InteractionProtocol.registry() do
      {:ok, registry} -> dispatch_batch(registry)
      {:error, :event_hub_disabled} -> dispatch_batch(:current)
      {:error, _} = error -> error
    end
  end

  defp dispatch_batch(protocol) do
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

      with {:ok, :registered} <- register_events(events, now, protocol) do
        acknowledge(events)
      end
    end)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, error}
  end

  defp register_events([], _now, _protocol), do: {:ok, :registered}

  defp register_events(events, now, protocol) do
    with {:ok, {todos, supported}} <- subscriptions(events, now, protocol),
         {:ok, :registered} <- register_todos(todos, now),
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

  defp subscriptions(events, now, :current) do
    ticket_sources = InteractionRoutes.ticket_sources(events)
    plans = Map.new(events, &{&1.id, InteractionRoutes.consumers(&1, ticket_sources)})
    {:ok, build_todos(events, plans, now)}
  end

  defp subscriptions(events, now, registry) do
    with {:ok, plans} <- InteractionProtocol.plan(registry, events) do
      {:ok, build_todos(events, plans, now)}
    end
  end

  defp build_todos(events, plans, now) do
    Enum.reduce(events, {[], []}, fn event, {rows, supported} ->
      case Map.fetch!(plans, event.id) do
        {:ok, consumers} ->
          {Enum.map(consumers, &%{consumer: &1, event_id: event.id}) ++ rows, [event | supported]}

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

  defp register_todos(rows, now) do
    {failed, supported} = Enum.split_with(rows, &(Map.get(&1, :status) == :failed))

    with {:ok, :registered} <- register_supported_todos(supported, now),
         {:ok, :registered} <- register_failed_todos(failed) do
      {:ok, :registered}
    end
  end

  defp register_supported_todos([], _now), do: {:ok, :registered}

  defp register_supported_todos(rows, now) do
    query =
      from(v in values(rows, %{consumer: :string, event_id: Ecto.UUID}),
        join: e in InteractionEvent,
        on: e.id == v.event_id,
        order_by: [v.consumer, e.stable_target_ref, e.type, e.emotion, e.id],
        select: %{
          event_id: e.id,
          consumer: v.consumer,
          subitem_ref: type(^"event", :string),
          partition: type(^0, :integer),
          target_type: type(e.target_type, :string),
          target_ref: e.stable_target_ref,
          type: type(e.type, :string),
          emotion: e.emotion,
          scope_ref: type(^"stable", :string),
          available_at: type(^now, :utc_datetime),
          inserted_at: type(^now, :utc_datetime),
          updated_at: type(^now, :utc_datetime)
        }
      )

    case Repo.insert_all(ConsumerTodo, query) do
      {count, _} when count == length(rows) -> {:ok, :registered}
      _ -> {:error, :interaction_todo_registration_incomplete}
    end
  end

  defp register_failed_todos([]), do: {:ok, :registered}

  defp register_failed_todos(rows) do
    case Repo.insert_all(ConsumerTodo, rows) do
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
