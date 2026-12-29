defmodule GroupherServer.CMS.Interactions.Projection.AsyncStats do
  @moduledoc """
  按规范互动维度批量发布统计和实际待办覆盖，锁后读取 Fact。

      Stats Todo -> progress / fence -> Fact -> Bitmap + Count + revision -> 精确确认
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    Publication,
    StatsPublicationFence,
    ReactionStats
  }

  alias CMS.Interactions.Projection.AsyncFacts
  alias CMS.Outbox.{InteractionProgress, InteractionQueue, InteractionWork}

  @consumer "stats"
  @publication_batch_size 8
  @post_dimension {"article", "upvote", "fixed"}

  @doc "选最老合格待办，保留修复份额，以同维度最多八目标事务发布。"
  def run do
    with {:ok, candidates} <- InteractionQueue.targets(@consumer) do
      repairs = repairs()

      selected =
        (Enum.take(repairs, 4) ++ candidates ++ repairs)
        |> Enum.uniq_by(&{AsyncFacts.key(&1), &1.target_ref})
        |> Enum.take(25)

      results =
        selected
        |> AsyncFacts.ordered_groups()
        |> Enum.flat_map(fn {dimension, group} ->
          group
          |> Enum.map(& &1.target_ref)
          |> Enum.chunk_every(@publication_batch_size)
          |> Enum.flat_map(&consume(&1, dimension))
        end)

      {:ok, results}
    end
  end

  @doc "检查是否存在具备消费资格的工作。"
  def pending? do
    case InteractionQueue.targets(@consumer, 1) do
      {:ok, [_ | _]} -> true
      _ -> repairs() != []
    end
  end

  @doc "登记目标维度的独立修复标记。"
  def repair(id, key \\ @post_dimension) do
    dim = dimension(key)

    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      [_] = lock_progress([id], dim, now)
      [fence] = lock_fences([id], dim, now)

      if fence.deleted do
        {:error, :deleted_target}
      else
        Repo.update_all(from(f in StatsPublicationFence, where: f.id == ^fence.id),
          set: [repair_required: true, updated_at: now]
        )

        {:ok, :scheduled}
      end
    end)
  end

  defp repairs do
    Repo.all(repairs_query(DateTime.utc_now(:second)))
  end

  @doc "复用统计消费者的修复资格条件，供派发器检查是否需要唤醒。"
  def repairs_query(now) do
    from(f in StatsPublicationFence,
      left_join: p in ConsumerProgress,
      on:
        p.consumer == ^@consumer and p.target_type == f.target_type and
          p.target_ref == f.target_ref and p.type == f.type and p.emotion == f.emotion and
          p.scope_ref == "stable",
      where: f.repair_required and not f.deleted,
      where: is_nil(p.id) or (p.status == :pending and p.available_at <= ^now),
      order_by: f.id,
      limit: 25,
      select: map(f, [:target_ref, :target_type, :type, :emotion])
    )
  end

  @doc "同一维度的正常或修复发布，共用版本凭证与短事务。"
  def publish(ids, key \\ @post_dimension) when length(ids) in 1..@publication_batch_size do
    dim = dimension(key)

    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      ids = Enum.sort(Enum.uniq(ids))
      progress = lock_progress(ids, dim, now)

      eligible =
        Enum.filter(
          progress,
          &(&1.status == :pending and DateTime.compare(&1.available_at, now) != :gt)
        )

      rows = publish_locked(Enum.map(eligible, & &1.target_ref), dim, now)
      confirm_progress(eligible, now)
      {:ok, rows}
    end)
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, error}
  end

  defp dimension({target_type, type, emotion}) do
    AsyncFacts.dimension(target_type, type, emotion)
  end

  defp consume([id], key) do
    dim = dimension(key)
    generation = current_generation(id, dim)

    case publish([id], key) do
      {:ok, rows} ->
        rows

      {:error, reason} ->
        case register_failure(id, dim, reason, generation) do
          {:ok, status} -> [%{target_ref: id, status: status}]
          {:error, _} = error -> [error]
        end
    end
  end

  defp consume(ids, key) do
    case publish(ids, key) do
      {:ok, rows} ->
        rows

      {:error, _reason} ->
        {left, right} = Enum.split(ids, div(length(ids), 2))
        consume(left, key) ++ consume(right, key)
    end
  end

  defp current_generation(id, dim) do
    Repo.one(
      from(p in progress_query([id], dim), select: {p.claim_generation, p.failure_generation})
    ) || {0, 0}
  end

  defp progress_query(ids, dim) do
    from(p in ConsumerProgress,
      where:
        p.consumer == ^@consumer and p.target_type == ^dim.target_type and p.target_ref in ^ids and
          p.type == ^dim.type and p.emotion == ^dim.emotion and p.scope_ref == "stable"
    )
  end

  defp lock_progress(ids, dim, now) do
    rows =
      Enum.map(ids, fn id ->
        %{
          consumer: @consumer,
          target_type: dim.target_type,
          target_ref: id,
          type: dim.type,
          emotion: dim.emotion,
          scope_ref: "stable",
          available_at: now,
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(ConsumerProgress, rows, on_conflict: :nothing)

    progress =
      Repo.all(from(p in progress_query(ids, dim), order_by: p.target_ref, lock: "FOR UPDATE"))

    verify(ids, Enum.map(progress, & &1.target_ref))
    progress
  end

  defp fence_query(ids, dim) do
    from(f in StatsPublicationFence,
      where:
        f.target_type == ^dim.target_type and f.target_ref in ^ids and f.type == ^dim.type and
          f.emotion == ^dim.emotion
    )
  end

  defp lock_fences(ids, dim, now) do
    rows =
      Enum.map(
        ids,
        &%{
          target_type: dim.target_type,
          target_ref: &1,
          type: dim.type,
          emotion: dim.emotion,
          inserted_at: now,
          updated_at: now
        }
      )

    Repo.insert_all(StatsPublicationFence, rows, on_conflict: :nothing)

    fences =
      Repo.all(from(f in fence_query(ids, dim), order_by: f.target_ref, lock: "FOR UPDATE"))

    verify(ids, Enum.map(fences, & &1.target_ref))
    fences
  end

  defp publish_locked([], _dim, _now), do: []

  defp publish_locked(ids, dim, now) do
    fences = lock_fences(ids, dim, now)
    physical = Enum.map(ids, &AsyncFacts.id(dim, &1))
    target_schema = AsyncFacts.live_query(dim)

    targets =
      Repo.all(from(t in target_schema, where: t.id in ^physical, select: t.id))
      |> Enum.map(&to_string/1)

    if Enum.any?(fences, &(&1.deleted or &1.target_ref not in targets)) do
      Repo.rollback(:deleted_target)
    end

    existing =
      Repo.all(
        from(s in ReactionStats,
          where:
            field(s, ^dim.field) in ^physical and s.type == ^dim.type and
              s.emotion == ^dim.emotion,
          select: field(s, ^dim.field)
        )
      )
      |> Enum.map(&to_string/1)

    selected = select_todos(ids, dim, now)
    grouped = Enum.group_by(selected, & &1.target_ref)

    rows =
      Enum.flat_map(fences, fn fence ->
        events = Map.get(grouped, fence.target_ref, [])

        rebuild =
          fence.repair_required or
            (fence.latest_revision > 0 and fence.target_ref not in existing) or
            Enum.any?(events, &is_nil(&1.actor))

        if events != [] or rebuild do
          [
            %{
              target_ref: fence.target_ref,
              target_id: AsyncFacts.id(dim, fence.target_ref),
              revision: fence.latest_revision + 1,
              rebuild: rebuild,
              events: events,
              actors: events |> Enum.map(& &1.actor) |> Enum.reject(&is_nil/1) |> Enum.uniq()
            }
          ]
        else
          []
        end
      end)

    apply_publications(rows, existing, dim, now)
    rows
  end

  defp todo_query(ids, dim) do
    from(t in ConsumerTodo,
      where:
        t.consumer == ^@consumer and t.target_type == ^dim.target_type and t.target_ref in ^ids and
          t.type == ^dim.type and t.emotion == ^dim.emotion and t.scope_ref == "stable"
    )
  end

  defp select_todos(ids, dim, now) do
    targets = Enum.map(ids, &%{target_ref: &1})

    per_target =
      from(t in ConsumerTodo,
        where:
          t.consumer == ^@consumer and t.target_type == ^dim.target_type and
            t.target_ref == parent_as(:target).target_ref and t.type == ^dim.type and
            t.emotion == ^dim.emotion and t.scope_ref == "stable" and t.status == :pending and
            t.available_at <= ^now,
        order_by: t.id,
        limit: 500,
        select: %{id: t.id, event_id: t.event_id, generation: t.generation},
        lock: "FOR UPDATE"
      )

    Repo.all(
      from(v in values(targets, %{target_ref: :string}),
        as: :target,
        inner_lateral_join: t in subquery(per_target),
        on: true,
        join: e in InteractionEvent,
        on: e.id == t.event_id,
        select: %{
          target_ref: v.target_ref,
          id: t.id,
          event_id: t.event_id,
          generation: t.generation,
          actor: e.identity_ref
        }
      )
    )
  end

  defp apply_publications([], _existing, _dim, _now), do: {:ok, :empty}

  defp apply_publications(rows, existing, dim, now) do
    sources = Enum.map(rows, &Map.take(&1, [:target_id, :actors]))

    facts =
      Repo.all(
        from(f in dim.fact,
          join: v in values(sources, %{target_id: dim.id_type, actors: {:array, :integer}}),
          on: field(f, ^dim.field) == v.target_id,
          where: f.user_id in v.actors,
          select: {field(f, ^dim.field), f.user_id}
        )
      )

    active = Enum.group_by(facts, &elem(&1, 0), &elem(&1, 1))

    changes =
      Enum.map(rows, fn row ->
        users = Map.get(active, row.target_id, [])

        %{
          target_id: row.target_id,
          revision: row.revision,
          active: users,
          removed: row.actors -- users,
          rebuild: row.rebuild
        }
      end)

    new = Enum.reject(changes, &(to_string(&1.target_id) in existing))
    previous = Enum.filter(changes, &(to_string(&1.target_id) in existing))
    insert_missing(new, dim, now)
    update_existing(previous, dim, now)
    advance_fences(rows, dim, now)
    register_publications(rows, dim, now)
    register_downstreams(rows, dim, now)
    confirm_todos(rows, now)
    {:ok, :published}
  end

  defp change_types(dim) do
    %{
      target_id: dim.id_type,
      revision: :integer,
      active: {:array, :integer},
      removed: {:array, :integer},
      rebuild: :boolean
    }
  end

  defp rebuilt(changes, dim) do
    ids = changes |> Enum.filter(& &1.rebuild) |> Enum.map(& &1.target_id)

    from(f in dim.fact,
      where: field(f, ^dim.field) in ^ids,
      group_by: field(f, ^dim.field),
      select: %{target_id: field(f, ^dim.field), bitmap: fragment("rb64_build_agg(?)", f.user_id)}
    )
  end

  defp insert_missing([], _dim, _now), do: {:ok, :empty}

  defp insert_missing(changes, dim, now) do
    computed =
      from(v in values(changes, change_types(dim)),
        left_join: b in subquery(rebuilt(changes, dim)),
        on: v.target_id == b.target_id,
        select: %{
          target_id: v.target_id,
          revision: v.revision,
          bitmap:
            fragment(
              "CASE WHEN ? THEN COALESCE(?, '{}'::roaringbitmap64) ELSE rb64_build(?::bigint[]) END",
              v.rebuild,
              b.bitmap,
              v.active
            )
        }
      )

    base =
      from(v in subquery(computed),
        select: %{
          target_type: type(^dim.target_type, :string),
          type: type(^dim.type, :string),
          emotion: type(^dim.emotion, :string),
          user_ids: v.bitmap,
          count: fragment("rb64_cardinality(?)", v.bitmap),
          revision: v.revision,
          published_at: type(^now, :utc_datetime)
        }
      )

    source =
      if dim.target_type == "article",
        do: from(v in base, select_merge: %{article_id: v.target_id}),
        else: from(v in base, select_merge: %{comment_id: v.target_id})

    {count, returned} = Repo.insert_all(ReactionStats, source, returning: [dim.field])

    verify(
      Enum.map(changes, & &1.target_id),
      Enum.map(returned, &Map.fetch!(&1, dim.field)),
      count
    )
  end

  defp update_existing([], _dim, _now), do: {:ok, :empty}

  defp update_existing(changes, dim, now) do
    computed =
      from(s in ReactionStats,
        join: v in values(changes, change_types(dim)),
        on: field(s, ^dim.field) == v.target_id,
        left_join: b in subquery(rebuilt(changes, dim)),
        on: field(s, ^dim.field) == b.target_id,
        where: s.type == ^dim.type and s.emotion == ^dim.emotion,
        select: %{
          id: s.id,
          revision: v.revision,
          bitmap:
            fragment(
              "CASE WHEN ? THEN COALESCE(?, '{}'::roaringbitmap64) ELSE (? - rb64_build(?::bigint[])) | rb64_build(?::bigint[]) END",
              v.rebuild,
              b.bitmap,
              s.user_ids,
              v.removed,
              v.active
            )
        }
      )

    {count, returned} =
      Repo.update_all(
        from(s in ReactionStats,
          join: v in subquery(computed),
          on: s.id == v.id,
          update: [
            set: [
              user_ids: v.bitmap,
              count: fragment("rb64_cardinality(?)", v.bitmap),
              revision: v.revision,
              published_at: ^now
            ]
          ],
          select: field(s, ^dim.field)
        ),
        []
      )

    verify(Enum.map(changes, & &1.target_id), returned, count)
  end

  defp advance_fences(rows, dim, now) do
    versions = Enum.map(rows, &Map.take(&1, [:target_ref, :revision]))

    {count, returned} =
      Repo.update_all(
        from(f in StatsPublicationFence,
          join: v in values(versions, %{target_ref: :string, revision: :integer}),
          on: f.target_ref == v.target_ref,
          where:
            f.target_type == ^dim.target_type and f.type == ^dim.type and
              f.emotion == ^dim.emotion and not f.deleted and f.latest_revision == v.revision - 1,
          update: [set: [latest_revision: v.revision, repair_required: false, updated_at: ^now]],
          select: f.target_ref
        ),
        []
      )

    verify(Enum.map(versions, & &1.target_ref), returned, count)
  end

  defp register_publications(rows, dim, now) do
    publications =
      Enum.map(rows, fn row ->
        %{
          target_type: dim.target_type,
          target_ref: row.target_ref,
          type: dim.type,
          emotion: dim.emotion,
          revision: row.revision,
          event_refs: Enum.map(row.events, & &1.event_id),
          published_at: now
        }
      end)

    {count, returned} =
      Repo.insert_all(Publication, publications, returning: [:target_ref, :revision])

    verify(
      Enum.map(publications, &{&1.target_ref, &1.revision}),
      Enum.map(returned, &{&1.target_ref, &1.revision}),
      count
    )
  end

  defp register_downstreams(rows, dim, now) do
    consumers =
      if dim.target_type == "article" and dim.type == "upvote" do
        case GroupherServer.Search.legacy_intent(fn -> {:ok, :register} end) do
          {:ok, :register} -> ["cache", "search"]
          {:ok, :suppressed} -> ["cache"]
          {:error, reason} -> Repo.rollback(reason)
        end
      else
        ["cache"]
      end

    attrs =
      for row <- rows,
          consumer <- repair_consumers(consumers, row, dim) do
        %{
          consumer: consumer,
          target_type: dim.target_type,
          target_ref: row.target_ref,
          type: dim.type,
          emotion: dim.emotion,
          scope_ref: "stable",
          requested: row.revision,
          oldest_pending_at: now,
          available_at: now,
          inserted_at: now,
          updated_at: now
        }
      end

    case InteractionProgress.request(attrs, now) do
      {:ok, :registered} -> {:ok, :registered}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp repair_consumers(consumers, %{rebuild: true}, %{type: type})
       when type in ["upvote", "emotion"] do
    ["ticket_repair" | consumers]
  end

  defp repair_consumers(consumers, _row, _dim), do: consumers

  defp confirm_todos(rows, now) do
    todos = Enum.flat_map(rows, & &1.events)
    ids = Enum.map(todos, & &1.id)

    {count, returned} =
      Repo.update_all(
        from(t in ConsumerTodo,
          where: t.id in ^ids and t.status == :pending,
          select: %{id: t.id, generation: t.generation}
        ),
        set: [status: :done, completed_at: now, updated_at: now]
      )

    verify(ids, Enum.map(returned, & &1.id), count)

    case InteractionWork.check_stats_results(todos, returned) do
      {:ok, _} -> {:ok, count}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp confirm_progress(progress, now) do
    ids = Enum.map(progress, & &1.id)

    # The target row is locked by publication and dispatch. A later dispatcher
    # either contributes before this check or increments requested after commit.
    pending =
      from(t in ConsumerTodo,
        where:
          t.consumer == parent_as(:progress).consumer and
            t.target_type == parent_as(:progress).target_type and
            t.target_ref == parent_as(:progress).target_ref and
            t.type == parent_as(:progress).type and t.emotion == parent_as(:progress).emotion and
            t.scope_ref == parent_as(:progress).scope_ref and
            t.status in [:pending, :claimed, :failed]
      )

    oldest =
      from(t in pending,
        join: e in InteractionEvent,
        on: e.id == t.event_id,
        order_by: t.id,
        limit: 1,
        select: %{occurred_at: e.occurred_at}
      )

    computed =
      from(p in ConsumerProgress,
        as: :progress,
        where: p.id in ^ids,
        left_lateral_join: e in subquery(oldest),
        on: true,
        select: %{
          id: p.id,
          applied:
            fragment(
              "CASE WHEN ? IS NOT NULL THEN ? ELSE ? END",
              e.occurred_at,
              p.applied,
              p.requested
            ),
          oldest_pending_at: e.occurred_at
        }
      )

    {count, returned} =
      Repo.update_all(
        from(p in ConsumerProgress,
          join: v in subquery(computed),
          on: p.id == v.id,
          select: p.id,
          update: [set: [applied: v.applied, oldest_pending_at: v.oldest_pending_at]]
        ),
        set: [attempts: 0, failure_reason: nil, updated_at: now],
        inc: [claim_generation: 1]
      )

    verify(ids, returned, count)
  end

  defp register_failure(id, dim, reason, generation) do
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      [progress] = lock_progress([id], dim, now)

      if {progress.claim_generation, progress.failure_generation} != generation do
        Repo.rollback(:stale_interaction_progress)
      end

      case reason do
        :deleted_target ->
          terminate(id, dim, progress, now)

        _ ->
          attempts = progress.attempts + 1
          status = if attempts >= 8, do: :failed, else: :pending
          delay = min(Integer.pow(2, min(attempts - 1, 6)), 60)

          Repo.update_all(from(p in ConsumerProgress, where: p.id == ^progress.id),
            set: [
              attempts: attempts,
              status: status,
              failure_reason: "stats_publish_failed",
              available_at: DateTime.add(now, delay, :second),
              updated_at: now
            ],
            inc: [failure_generation: 1]
          )

          {:ok, status}
      end
    end)
  end

  defp terminate(id, dim, progress, now) do
    [fence] = lock_fences([id], dim, now)

    Repo.update_all(from(f in StatsPublicationFence, where: f.id == ^fence.id),
      set: [
        deleted: true,
        deletion_revision: fence.latest_revision,
        repair_required: false,
        updated_at: now
      ]
    )

    Repo.update_all(from(t in todo_query([id], dim), where: t.status == :pending),
      set: [status: :terminated, completed_at: now, updated_at: now]
    )

    Repo.update_all(
      from(p in ConsumerProgress,
        where: p.id == ^progress.id,
        update: [set: [applied: p.requested]]
      ),
      set: [status: :terminated, oldest_pending_at: nil, updated_at: now]
    )

    {:ok, :terminated}
  end

  defp verify(expected, actual, count \\ nil) do
    if Enum.sort(expected) == Enum.sort(actual) and (is_nil(count) or count == length(expected)) do
      {:ok, :verified}
    else
      Repo.rollback(:interaction_publication_identity_mismatch)
    end
  end
end
