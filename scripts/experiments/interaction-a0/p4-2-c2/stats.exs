defmodule InteractionA0.P42C2.Stats do
  @moduledoc "A0 G4 有界四目标集合发布，单目标领域失败沿用 C1。"
  import Ecto.Query
  alias InteractionA0.BackgroundRepo, as: Repo
  alias InteractionA0.ConsumerProgress, as: Progress
  alias InteractionA0.P42Publication.{Coverage, Publisher, ScopedBackground}
  alias GroupherServer.CMS.Model.{Article, ArticleUpvote}

  @targets %{article_id: Ecto.UUID}
  @changes %{
    article_id: Ecto.UUID,
    revision: :integer,
    active: {:array, :integer},
    removed: {:array, :integer},
    rebuild: :boolean
  }
  @versions %{article_id: Ecto.UUID, revision: :integer}
  @progress %{article_id: Ecto.UUID, generation: :integer}

  def job(ids, opts \\ []) do
    targets = ScopedBackground.stats_targets(ids)
    opts = Keyword.put(opts, :targets_claimed, Coverage.now())
    targets |> Enum.chunk_every(4) |> Enum.flat_map(&consume(&1, opts))
  end

  def consume(targets, opts \\ []) when length(targets) in 1..4 do
    result =
      try do
        Coverage.transaction(:stats_batch, opts, fn -> publish(targets, opts) end)
      rescue
        error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, error}
      end

    case result do
      {:ok, rows} ->
        [%{targets: targets, status: :committed, rows: rows}]

      {:error, reason} ->
        failure = %{targets: targets, status: :rolled_back, reason: inspect(reason)}

        if length(targets) == 1 do
          [target] = targets

          result =
            Coverage.transaction(:stats, opts, fn ->
              Progress.run("stats", target, fn ->
                Publisher.publish(:g4, target, 500,
                  before_commit: fn -> inject(opts, [target]) end
                )
              end)
            end)

          [failure, %{targets: targets, status: :single_fallback, result: result}]
        else
          {left, right} = Enum.split(targets, div(length(targets), 2))
          [failure | consume(left, opts) ++ consume(right, opts)]
        end
    end
  end

  def publish(targets, opts \\ []) when length(targets) in 1..4 do
    ids = Enum.sort(Enum.uniq(targets))
    true = length(ids) == length(targets)

    Repo.transaction(
      fn ->
        now = DateTime.utc_now()

        Repo.insert_all(
          "a0_boundary_consumer_progress",
          Enum.map(
            ids,
            &%{article_id: Ecto.UUID.dump!(&1), consumer: "stats", available_at: now}
          ),
          on_conflict: :nothing
        )

        progresses =
          Repo.all(
            from(p in "a0_boundary_consumer_progress",
              where: p.consumer == "stats" and p.article_id in ^raw(ids),
              order_by: p.article_id,
              select: %{
                article_id: type(p.article_id, Ecto.UUID),
                generation: p.generation,
                eligible: not p.failed and p.available_at <= ^now
              },
              lock: "FOR UPDATE"
            )
          )

        verify(ids, Enum.map(progresses, & &1.article_id))
        progresses = Enum.filter(progresses, & &1.eligible)

        if progresses == [] do
          []
        else
          active_ids = Enum.map(progresses, & &1.article_id)

          Repo.insert_all(
            "a0_boundary_publications",
            Enum.map(
              active_ids,
              &%{article_id: Ecto.UUID.dump!(&1), revision: 0, deleted: false}
            ),
            on_conflict: :nothing
          )

          fences =
            Repo.all(
              from(p in "a0_boundary_publications",
                where: p.article_id in ^raw(active_ids),
                order_by: p.article_id,
                select: %{
                  article_id: type(p.article_id, Ecto.UUID),
                  revision: p.revision,
                  deleted: p.deleted
                },
                lock: "FOR UPDATE"
              )
            )

          verify(active_ids, Enum.map(fences, & &1.article_id))
          if opts[:locked], do: opts[:locked].(active_ids)
          articles = Repo.all(from(a in Article, where: a.id in ^active_ids, select: a.id))

          if Enum.any?(fences, &(&1.deleted or &1.article_id not in articles)),
            do: Repo.rollback(:deleted)

          existing =
            Repo.all(
              from(s in "a0_boundary_stats",
                where: s.article_id in ^raw(active_ids),
                select: type(s.article_id, Ecto.UUID)
              )
            )

          selected = select_todos(active_ids)
          if opts[:selected], do: opts[:selected].(selected)
          grouped = Enum.group_by(selected, & &1.article_id)

          publishable =
            Enum.flat_map(fences, fn fence ->
              events = Map.get(grouped, fence.article_id, [])
              rebuild = fence.revision > 0 and fence.article_id not in existing

              if events != [] or rebuild do
                [
                  %{
                    article_id: fence.article_id,
                    revision: fence.revision + 1,
                    rebuild: rebuild,
                    events: events,
                    actors: Enum.uniq(Enum.map(events, & &1.actor))
                  }
                ]
              else
                []
              end
            end)

          if publishable != [], do: apply_publications(publishable, existing)
          updated = Enum.map(progresses, &%{article_id: &1.article_id, generation: &1.generation})

          {n, returned} =
            Repo.update_all(
              from(p in "a0_boundary_consumer_progress",
                join: v in values(updated, @progress),
                on: p.article_id == v.article_id and p.generation == v.generation,
                where: p.consumer == "stats",
                update: [set: [generation: v.generation + 1, attempts: 0, reason_code: nil]],
                select: type(p.article_id, Ecto.UUID)
              ),
              []
            )

          verify(active_ids, returned, n)

          evidence =
            Enum.map(
              publishable,
              &%{
                article: Ecto.UUID.dump!(&1.article_id),
                revision: &1.revision,
                events: Enum.map(&1.events, fn e -> e.event_id end)
              }
            )

          Coverage.note(%{publications: evidence})
          inject(opts, active_ids)
          evidence
        end
      end,
      timeout: 5_000
    )
  end

  defp select_todos(ids) do
    targets = Enum.map(ids, &%{article_id: &1})

    per_target =
      from(t in "a0_boundary_todos",
        where: t.article_id == parent_as(:target).article_id and not t.done,
        order_by: t.id,
        limit: 500,
        select: %{id: t.id, event_id: t.event_id},
        lock: "FOR UPDATE"
      )

    Repo.all(
      from(v in values(targets, @targets),
        as: :target,
        inner_lateral_join: t in subquery(per_target),
        on: true,
        join: e in "a0_boundary_events",
        on: e.id == t.event_id,
        select: %{article_id: v.article_id, id: t.id, event_id: t.event_id, actor: e.actor_id}
      )
    )
  end

  defp apply_publications(rows, existing) do
    sources = Enum.map(rows, &Map.take(&1, [:article_id, :actors, :rebuild]))
    types = %{article_id: Ecto.UUID, actors: {:array, :integer}, rebuild: :boolean}

    facts =
      Repo.all(
        from(f in ArticleUpvote,
          join: v in values(sources, types),
          on: f.article_id == v.article_id,
          where: v.rebuild or f.user_id in v.actors,
          select: {f.article_id, f.user_id}
        )
      )

    active = Enum.group_by(facts, &elem(&1, 0), &elem(&1, 1))

    changes =
      Enum.map(rows, fn r ->
        users = Map.get(active, r.article_id, [])

        %{
          article_id: r.article_id,
          revision: r.revision,
          active: users,
          removed: r.actors -- users,
          rebuild: r.rebuild
        }
      end)

    missing = Enum.reject(changes, &(&1.article_id in existing))

    if missing != [] do
      Repo.insert_all(
        "a0_boundary_stats",
        Enum.map(missing, &%{article_id: Ecto.UUID.dump!(&1.article_id), count: 0, revision: 0}),
        on_conflict: :nothing
      )
    end

    computed =
      from(s in "a0_boundary_stats",
        join: v in values(changes, @changes),
        on: s.article_id == v.article_id,
        select: %{
          article_id: v.article_id,
          revision: v.revision,
          bitmap:
            fragment(
              "CASE WHEN ? THEN rb64_build(?::bigint[]) ELSE (? - rb64_build(?::bigint[])) | rb64_build(?::bigint[]) END",
              v.rebuild,
              v.active,
              s.user_ids,
              v.removed,
              v.active
            )
        }
      )

    {n, ids} =
      Repo.update_all(
        from(s in "a0_boundary_stats",
          join: v in subquery(computed),
          on: s.article_id == v.article_id,
          update: [
            set: [
              user_ids: v.bitmap,
              count: fragment("rb64_cardinality(?)", v.bitmap),
              revision: v.revision
            ]
          ],
          select: type(s.article_id, Ecto.UUID)
        ),
        []
      )

    expected = Enum.map(rows, & &1.article_id)
    verify(expected, ids, n)
    versions = Enum.map(rows, &Map.take(&1, [:article_id, :revision]))

    {n, ids} =
      Repo.update_all(
        from(p in "a0_boundary_publications",
          join: v in values(versions, @versions),
          on: p.article_id == v.article_id,
          where: p.revision == v.revision - 1,
          update: [set: [revision: v.revision]],
          select: type(p.article_id, Ecto.UUID)
        ),
        []
      )

    verify(expected, ids, n)

    {n, receipts} =
      Repo.insert_all(
        "a0_boundary_publication_events",
        Enum.map(versions, &%{article_id: Ecto.UUID.dump!(&1.article_id), revision: &1.revision}),
        returning: [:article_id, :revision]
      )

    verify(
      Enum.map(versions, &{Ecto.UUID.dump!(&1.article_id), &1.revision}),
      Enum.map(receipts, &{&1.article_id, &1.revision}),
      n
    )

    todo_ids = Enum.flat_map(rows, &Enum.map(&1.events, fn e -> e.id end))

    if todo_ids != [] do
      {n, returned} =
        Repo.update_all(
          from(t in "a0_boundary_todos", where: t.id in ^todo_ids and not t.done, select: t.id),
          set: [done: true]
        )

      verify(todo_ids, returned, n)
    end
  end

  defp raw(ids), do: Enum.map(ids, &Ecto.UUID.dump!/1)

  defp verify(expected, actual, n \\ nil) do
    unless Enum.sort(expected) == Enum.sort(actual) and (is_nil(n) or n == length(expected)),
      do: Repo.rollback(:identity_mismatch)
  end

  defp inject(opts, ids) do
    if callback = opts[:before_commit], do: callback.(ids)
  end
end
