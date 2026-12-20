defmodule GroupherServer.CMS.Interactions.Projection.AsyncStats do
  @moduledoc """
  批量发布 Post 点赞统计，锁定目标进度与独立版本后读取当前 Fact。

      Stats Todo -> progress / fence -> Fact -> Bitmap + Count + revision -> 精确确认
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    Publication,
    PublicationFence,
    ReactionStats
  }

  alias CMS.Model.{Article, ArticleUpvote}
  alias CMS.Outbox.InteractionQueue

  @consumer "stats"
  @target_types %{target_ref: :string}
  @changes %{
    article_id: Ecto.UUID,
    revision: :integer,
    active: {:array, :integer},
    removed: {:array, :integer},
    rebuild: :boolean
  }
  @versions %{target_ref: :string, revision: :integer}

  @doc "领取最多二十五个目标，按原领取顺序分为有界发布事务。"
  def run do
    with {:ok, candidates} <- InteractionQueue.targets(@consumer) do
      ids = Enum.map(candidates, & &1.target_ref)
      selected = Enum.uniq(ids ++ repairs()) |> Enum.take(25)
      results = selected |> Enum.chunk_every(4) |> Enum.flat_map(&consume/1)
      {:ok, results}
    end
  end

  @doc "检查具备消费资格的待办或持久修复标记。"
  def pending? do
    case InteractionQueue.targets(@consumer, 1) do
      {:ok, [_ | _]} -> true
      _ -> repairs() != []
    end
  end

  @doc "登记独立修复版本，使后台在没有新互动时也能重建。"
  def repair(article_id) do
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      [_] = lock_progress([article_id], now)
      [fence] = lock_fences([article_id], now)

      if fence.deleted do
        {:error, :deleted_target}
      else
        Repo.update_all(from(f in PublicationFence, where: f.id == ^fence.id),
          set: [repair_required: true, updated_at: now]
        )

        {:ok, :scheduled}
      end
    end)
  end

  defp repairs do
    now = DateTime.utc_now(:second)

    Repo.all(
      from(f in PublicationFence,
        left_join: p in ConsumerProgress,
        on:
          p.consumer == ^@consumer and p.target_type == f.target_type and
            p.target_ref == f.target_ref and p.type == f.type and p.emotion == f.emotion,
        where:
          f.repair_required and not f.deleted and f.target_type == "article" and
            f.type == "upvote" and f.emotion == "fixed",
        where: is_nil(p.id) or (p.status == :pending and p.available_at <= ^now),
        order_by: f.id,
        limit: 25,
        select: f.target_ref
      )
    )
  end

  @doc "对一个至四个 Post 执行集合发布；失败则有限拆分。"
  def consume([id]) do
    generation = current_generation(id)

    case publish([id]) do
      {:ok, rows} ->
        rows

      {:error, reason} ->
        case register_failure(id, reason, generation) do
          {:ok, status} -> [%{target_ref: id, status: status}]
          {:error, _} = error -> [error]
        end
    end
  end

  def consume(ids) when length(ids) in 2..4 do
    case publish(ids) do
      {:ok, rows} -> rows
      {:error, reason} -> isolate(ids, reason)
    end
  end

  defp current_generation(id) do
    Repo.one(
      from(p in ConsumerProgress,
        where:
          p.consumer == ^@consumer and p.target_type == "article" and p.target_ref == ^id and
            p.type == "upvote" and p.emotion == "fixed" and p.scope_ref == "stable",
        select: {p.claim_generation, p.failure_generation}
      )
    ) || {0, 0}
  end

  defp isolate(ids, _reason) do
    {left, right} = Enum.split(ids, div(length(ids), 2))
    consume(left) ++ consume(right)
  end

  @doc "正常集合与修复共用目标版本锁。"
  def publish(ids) when length(ids) in 1..4 do
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      ids = Enum.sort(Enum.uniq(ids))
      progress = lock_progress(ids, now)

      eligible =
        Enum.filter(
          progress,
          &(&1.status == :pending and DateTime.compare(&1.available_at, now) != :gt)
        )

      active_ids = Enum.map(eligible, & &1.target_ref)
      rows = publish_locked(active_ids, now)
      confirm_progress(eligible, now)
      {:ok, rows}
    end)
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, error}
  end

  defp lock_progress(ids, now) do
    rows =
      Enum.map(ids, fn id ->
        %{
          consumer: @consumer,
          target_type: "article",
          target_ref: id,
          type: "upvote",
          emotion: "fixed",
          scope_ref: "stable",
          available_at: now,
          inserted_at: now,
          updated_at: now
        }
      end)

    Repo.insert_all(ConsumerProgress, rows, on_conflict: :nothing)

    progress =
      Repo.all(
        from(p in ConsumerProgress,
          where:
            p.consumer == ^@consumer and p.target_type == "article" and p.target_ref in ^ids and
              p.type == "upvote" and p.emotion == "fixed" and p.scope_ref == "stable",
          order_by: p.target_ref,
          lock: "FOR UPDATE"
        )
      )

    verify(ids, Enum.map(progress, & &1.target_ref))
    progress
  end

  defp lock_fences(ids, now) do
    rows =
      Enum.map(
        ids,
        &%{
          target_type: "article",
          target_ref: &1,
          type: "upvote",
          emotion: "fixed",
          inserted_at: now,
          updated_at: now
        }
      )

    Repo.insert_all(PublicationFence, rows, on_conflict: :nothing)

    fences =
      Repo.all(
        from(f in PublicationFence,
          where:
            f.target_type == "article" and f.target_ref in ^ids and f.type == "upvote" and
              f.emotion == "fixed",
          order_by: f.target_ref,
          lock: "FOR UPDATE"
        )
      )

    verify(ids, Enum.map(fences, & &1.target_ref))
    fences
  end

  defp publish_locked([], _now), do: []

  defp publish_locked(ids, now) do
    fences = lock_fences(ids, now)
    articles = Repo.all(from(a in Article, where: a.id in ^ids, select: a.id))

    if Enum.any?(fences, &(&1.deleted or &1.target_ref not in articles)) do
      Repo.rollback(:deleted_target)
    end

    existing =
      Repo.all(
        from(s in ReactionStats,
          where: s.article_id in ^ids and s.type == "upvote" and s.emotion == "fixed",
          select: s.article_id
        )
      )

    selected = select_todos(ids, now)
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
              article_id: fence.target_ref,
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

    apply_publications(rows, existing, now)
    rows
  end

  defp select_todos(ids, now) do
    targets = Enum.map(ids, &%{target_ref: &1})

    per_target =
      from(t in ConsumerTodo,
        where:
          t.consumer == ^@consumer and t.target_type == "article" and
            t.target_ref == parent_as(:target).target_ref and t.type == "upvote" and
            t.emotion == "fixed" and t.status == :pending and t.available_at <= ^now,
        order_by: t.id,
        limit: 500,
        select: %{id: t.id, event_id: t.event_id},
        lock: "FOR UPDATE"
      )

    Repo.all(
      from(v in values(targets, @target_types),
        as: :target,
        inner_lateral_join: t in subquery(per_target),
        on: true,
        join: e in InteractionEvent,
        on: e.id == t.event_id,
        select: %{target_ref: v.target_ref, id: t.id, event_id: t.event_id, actor: e.identity_ref}
      )
    )
  end

  defp apply_publications([], _existing, _now), do: {:ok, :empty}

  defp apply_publications(rows, existing, now) do
    sources = Enum.map(rows, &Map.take(&1, [:article_id, :actors]))

    facts =
      Repo.all(
        from(f in ArticleUpvote,
          join: v in values(sources, %{article_id: Ecto.UUID, actors: {:array, :integer}}),
          on: f.article_id == v.article_id,
          where: f.user_id in v.actors,
          select: {f.article_id, f.user_id}
        )
      )

    active = Enum.group_by(facts, &elem(&1, 0), &elem(&1, 1))

    changes =
      Enum.map(rows, fn row ->
        users = Map.get(active, row.article_id, [])

        %{
          article_id: row.article_id,
          revision: row.revision,
          active: users,
          removed: row.actors -- users,
          rebuild: row.rebuild
        }
      end)

    new = Enum.reject(changes, &(&1.article_id in existing))
    previous = Enum.filter(changes, &(&1.article_id in existing))
    insert_missing(new, now)
    update_existing(previous, now)
    advance_fences(rows, now)
    register_publications(rows, now)
    register_downstreams(rows, now)
    confirm_todos(rows, now)
    {:ok, :published}
  end

  defp rebuilt(changes) do
    ids = changes |> Enum.filter(& &1.rebuild) |> Enum.map(& &1.article_id)

    from(f in ArticleUpvote,
      where: f.article_id in ^ids,
      group_by: f.article_id,
      select: %{article_id: f.article_id, bitmap: fragment("rb64_build_agg(?)", f.user_id)}
    )
  end

  defp insert_missing([], _now), do: {:ok, :empty}

  defp insert_missing(changes, now) do
    computed =
      from(v in values(changes, @changes),
        left_join: b in subquery(rebuilt(changes)),
        on: v.article_id == b.article_id,
        select: %{
          article_id: v.article_id,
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

    source =
      from(v in subquery(computed),
        select: %{
          article_id: v.article_id,
          target_type: "article",
          type: "upvote",
          emotion: "fixed",
          user_ids: v.bitmap,
          count: fragment("rb64_cardinality(?)", v.bitmap),
          revision: v.revision,
          published_at: type(^now, :utc_datetime)
        }
      )

    {count, returned} = Repo.insert_all(ReactionStats, source, returning: [:article_id])
    verify(Enum.map(changes, & &1.article_id), Enum.map(returned, & &1.article_id), count)
  end

  defp update_existing([], _now), do: {:ok, :empty}

  defp update_existing(changes, now) do
    computed =
      from(s in ReactionStats,
        join: v in values(changes, @changes),
        on: s.article_id == v.article_id,
        left_join: b in subquery(rebuilt(changes)),
        on: s.article_id == b.article_id,
        where: s.type == "upvote" and s.emotion == "fixed",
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
          select: s.article_id
        ),
        []
      )

    verify(Enum.map(changes, & &1.article_id), returned, count)
  end

  defp advance_fences(rows, now) do
    versions = Enum.map(rows, &%{target_ref: &1.article_id, revision: &1.revision})

    {count, returned} =
      Repo.update_all(
        from(f in PublicationFence,
          join: v in values(versions, @versions),
          on: f.target_ref == v.target_ref,
          where:
            f.target_type == "article" and f.type == "upvote" and f.emotion == "fixed" and
              not f.deleted and f.latest_revision == v.revision - 1,
          update: [set: [latest_revision: v.revision, repair_required: false, updated_at: ^now]],
          select: f.target_ref
        ),
        []
      )

    verify(Enum.map(versions, & &1.target_ref), returned, count)
  end

  defp register_publications(rows, now) do
    publications =
      Enum.map(rows, fn row ->
        %{
          target_type: "article",
          target_ref: row.article_id,
          type: "upvote",
          emotion: "fixed",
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

  defp register_downstreams(rows, now) do
    attrs =
      for consumer <- ["cache", "search"], row <- rows do
        %{
          consumer: consumer,
          target_type: "article",
          target_ref: row.article_id,
          type: "upvote",
          emotion: "fixed",
          scope_ref: "stable",
          requested: row.revision,
          oldest_pending_at: now,
          available_at: now,
          inserted_at: now,
          updated_at: now
        }
      end

    update =
      from(p in ConsumerProgress,
        update: [
          set: [
            requested: fragment("GREATEST(?, EXCLUDED.requested)", p.requested),
            oldest_pending_at:
              fragment(
                "CASE WHEN ? = ? THEN EXCLUDED.oldest_pending_at ELSE ? END",
                p.requested,
                p.applied,
                p.oldest_pending_at
              ),
            updated_at: ^now
          ]
        ]
      )

    {count, _} =
      Repo.insert_all(ConsumerProgress, attrs,
        conflict_target: [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref],
        on_conflict: update
      )

    if count == length(attrs),
      do: {:ok, :registered},
      else: Repo.rollback(:publication_downstream_incomplete)
  end

  defp confirm_todos(rows, now) do
    ids = Enum.flat_map(rows, &Enum.map(&1.events, fn event -> event.id end))

    {count, returned} =
      Repo.update_all(
        from(t in ConsumerTodo, where: t.id in ^ids and t.status == :pending, select: t.id),
        set: [status: :done, completed_at: now, updated_at: now]
      )

    verify(ids, returned, count)
  end

  defp confirm_progress(progress, now) do
    ids = Enum.map(progress, & &1.id)

    {count, returned} =
      Repo.update_all(from(p in ConsumerProgress, where: p.id in ^ids, select: p.id),
        set: [attempts: 0, failure_reason: nil, updated_at: now],
        inc: [claim_generation: 1]
      )

    verify(ids, returned, count)
  end

  defp register_failure(id, reason, generation) do
    Repo.transact_result(fn ->
      now = DateTime.utc_now(:second)
      [progress] = lock_progress([id], now)

      if {progress.claim_generation, progress.failure_generation} != generation do
        Repo.rollback(:stale_interaction_progress)
      end

      case reason do
        :deleted_target ->
          terminate(id, progress, now)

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

  defp terminate(id, progress, now) do
    [fence] = lock_fences([id], now)

    Repo.update_all(from(f in PublicationFence, where: f.id == ^fence.id),
      set: [
        deleted: true,
        deletion_revision: fence.latest_revision,
        repair_required: false,
        updated_at: now
      ]
    )

    Repo.update_all(
      from(t in ConsumerTodo,
        where:
          t.consumer == ^@consumer and t.target_type == "article" and t.target_ref == ^id and
            t.type == "upvote" and t.emotion == "fixed" and t.status == :pending
      ),
      set: [status: :terminated, completed_at: now, updated_at: now]
    )

    Repo.update_all(from(p in ConsumerProgress, where: p.id == ^progress.id),
      set: [status: :terminated, updated_at: now]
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
