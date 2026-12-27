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
  alias CMS.Interactions.{InboxOrigin, MemberPreviews, Projection.AsyncStats}
  alias CMS.Outbox.{InteractionProgress, InteractionQueue}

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
    Process.send_after(self(), :dispatch, @poll_ms)
    now = DateTime.utc_now(:second)

    # Read bounded readiness probes with one checkout, then release the
    # connection before inserting Oban jobs. These are advisory hints; the
    # unique insert and the consumer's exact claims remain authoritative.
    ready =
      Repo.checkout(fn ->
        scheduled = scheduled_roles(now)
        ready_roles(scheduled, now)
      end)

    Enum.each(ready, &schedule_role/1)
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

  defp ready_roles(scheduled, now) do
    candidates =
      [
        :dispatch,
        :stats,
        :preview,
        :analysis,
        :ticket,
        :achievement,
        :notification,
        :search,
        :cache,
        :ticket_repair
      ]
      |> Enum.reject(&MapSet.member?(scheduled, Atom.to_string(&1)))

    todo_roles =
      Enum.filter(candidates, &(&1 in [:analysis, :ticket, :achievement, :notification]))

    publication_roles = Enum.filter(candidates, &(&1 in [:search, :cache, :ticket_repair]))
    {:ok, todos} = InteractionQueue.ready_consumers(Enum.map(todo_roles, &Atom.to_string/1), now)
    publications = publication_ready(Enum.map(publication_roles, &Atom.to_string/1), now)

    Enum.filter(candidates, fn
      :analysis ->
        MapSet.member?(todos, "analysis") or Analysis.interaction_repair_pending?()

      role when role in [:ticket, :achievement, :notification] ->
        MapSet.member?(todos, Atom.to_string(role))

      role when role in [:search, :cache, :ticket_repair] ->
        MapSet.member?(publications, Atom.to_string(role))

      role ->
        pending?(role, now)
    end)
  end

  defp pending?(:dispatch, now) do
    Repo.exists?(from(e in InteractionEvent, where: e.wakeup_pending and e.available_at <= ^now))
  end

  defp pending?(:stats, _now), do: AsyncStats.pending?()
  defp pending?(:preview, _now), do: MemberPreviews.pending?()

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
  defp scheduled_roles(now) do
    cutoff = DateTime.add(now, -60, :second)

    workers =
      Enum.map([Jobs.InteractionDispatch, Jobs.InteractionConsume], &Oban.Worker.to_string/1)

    Repo.all(
      from(j in Oban.Job,
        where:
          j.worker in ^workers and j.inserted_at > ^cutoff and
            fragment(
              "? IN ('interaction_dispatch','interaction_stats','interaction_preview','interaction_effects')",
              j.queue
            ) and
            fragment("? IN ('available','scheduled','executing','retryable')", j.state),
        select: fragment("COALESCE(?->>'role', 'dispatch')", j.args)
      )
    )
    |> MapSet.new()
  end

  defp publication_ready([], _now), do: MapSet.new()

  defp publication_ready(consumers, now) do
    roles = Enum.map(consumers, &%{consumer: &1})

    pending =
      from(p in ConsumerProgress,
        where:
          p.consumer == parent_as(:role).consumer and
            ((p.status == :pending and p.requested > p.applied and p.available_at <= ^now) or
               (p.status == :claimed and p.lease_until <= ^now)),
        select: 1
      )

    Repo.all(
      from(r in values(roles, %{consumer: :string}),
        as: :role,
        where: exists(subquery(pending)),
        select: r.consumer
      )
    )
    |> MapSet.new()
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
    scheduled = scheduled_roles(DateTime.utc_now(:second))

    for role <- [:stats, :preview], not MapSet.member?(scheduled, Atom.to_string(role)) do
      schedule_consumer(role)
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

    with {:ok, :registered} <- register_todos(todos, now),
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
    ticket_sources = registered_ticket_sources(events)

    Enum.reduce(events, {[], []}, fn event, {rows, supported} ->
      case consumers(event, ticket_sources) do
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

  defp registered_ticket_sources(events) do
    ids =
      for event <- events,
          event.target_type == :article and event.article_thread != "post" and
            event.type in [:upvote, :emotion],
          do: event.article_ref

    case ids do
      [] ->
        MapSet.new()

      _ ->
        Repo.all(
          from(s in CMS.Tickets.Model.InteractionSource,
            where: s.article_id in ^Enum.uniq(ids),
            select: s.article_id
          )
        )
        |> MapSet.new()
    end
  end

  defp consumers(
         %InteractionEvent{
           target_type: :article,
           type: :upvote,
           action: action
         } = event,
         ticket_sources
       ) do
    roles = article_feedback_roles(event, ticket_sources)
    roles = if action == :add, do: ["achievement" | roles], else: roles
    roles = if action == :add or InboxOrigin.enabled?(), do: ["notification" | roles], else: roles
    {:ok, roles}
  end

  defp consumers(%InteractionEvent{target_type: :article, type: :emotion} = event, ticket_sources) do
    {:ok, article_feedback_roles(event, ticket_sources)}
  end

  defp consumers(%InteractionEvent{target_type: :article, type: :collect}, _ticket_sources) do
    {:ok, ["stats", "analysis", "achievement", "notification"]}
  end

  defp consumers(
         %InteractionEvent{target_type: :comment, type: type, action: action},
         _ticket_sources
       )
       when type in [:upvote, :emotion] do
    notify? = action == :add or (type == :upvote and InboxOrigin.enabled?())
    {:ok, if(notify?, do: ["stats", "ticket", "notification"], else: ["stats", "ticket"])}
  end

  defp consumers(event, _ticket_sources) do
    {:error, {:unsupported_interaction_source, event.id}}
  end

  defp article_feedback_roles(event, ticket_sources) do
    if event.article_thread == "post" or MapSet.member?(ticket_sources, event.article_ref) do
      ["ticket", "stats", "analysis"]
    else
      ["stats", "analysis"]
    end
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
