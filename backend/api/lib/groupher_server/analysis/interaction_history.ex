defmodule GroupherServer.Analysis.InteractionHistory do
  @moduledoc """
  按既定五年历史窗口分批清理小时、旧检查点和已经释放来源的动作账本。

      Valid checkpoint -> retained floor -> bounded history cleanup
  """

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.ArticleInsights.Calendar
  alias Helper.Datetime

  alias Analysis.Model.{
    InteractionAction,
    InteractionCheckpoint,
    InteractionHour,
    InteractionProgress
  }

  @doc "将超过小时保留期的净变化归并为 UTC 日，同一事务移除对应小时行。"
  def compact!(now, limit) do
    cutoff =
      now
      |> Datetime.shift(months: -Analysis.Config.hourly_metric_retention_months())
      |> Calendar.floor(:day)

    candidates =
      Repo.all(
        from(h in InteractionHour,
          where: h.granularity == "hour" and h.bucket_started_at < ^cutoff,
          order_by: [asc: h.bucket_started_at, asc: h.id],
          limit: ^limit,
          select: {h.article_id, h.type, h.emotion}
        )
      )
      |> Enum.uniq()
      |> Enum.take(25)
      |> Enum.sort()

    count =
      Enum.reduce_while(candidates, 0, fn {article, type, emotion}, count ->
        remaining = limit - count
        compacted = compact_target(article, type, emotion, cutoff, now, remaining)
        total = count + compacted
        if total >= limit, do: {:halt, total}, else: {:cont, total}
      end)

    {count,
     Repo.exists?(
       from(h in InteractionHour,
         where: h.granularity == "hour" and h.bucket_started_at < ^cutoff
       )
     )}
  end

  defp compact_target(article, type, emotion, cutoff, now, limit) do
    with article when not is_nil(article) <-
           Repo.one(
             from(a in CMS.Model.Article,
               where: a.id == ^article,
               select: a.id,
               lock: "FOR KEY SHARE SKIP LOCKED"
             )
           ),
         %InteractionProgress{} <-
           Repo.one(
             from(p in InteractionProgress,
               where: p.article_id == ^article and p.type == ^type and p.emotion == ^emotion,
               lock: "FOR UPDATE SKIP LOCKED"
             )
           ) do
      rows =
        Repo.all(
          from(h in InteractionHour,
            where: h.article_id == ^article and h.type == ^type and h.emotion == ^emotion,
            where: h.granularity == "hour" and h.bucket_started_at < ^cutoff,
            order_by: [asc: h.bucket_started_at, asc: h.id],
            limit: ^limit,
            lock: "FOR UPDATE SKIP LOCKED"
          )
        )

      merge_days(rows, now)
      ids = Enum.map(rows, & &1.id)
      {count, _} = Repo.delete_all(from(h in InteractionHour, where: h.id in ^ids))
      count
    else
      nil -> 0
    end
  end

  defp merge_days(rows, now) do
    dimensions = [:article_id, :type, :emotion, :bucket_started_at, :granularity]

    days =
      rows
      |> Enum.group_by(fn row ->
        row
        |> Map.take(dimensions)
        |> Map.put(:granularity, "day")
        |> Map.put(:bucket_started_at, Calendar.floor(row.bucket_started_at, :day))
      end)
      |> Enum.map(fn {key, hours} ->
        Map.merge(key, %{
          adds: Enum.sum_by(hours, & &1.adds),
          removes: Enum.sum_by(hours, & &1.removes),
          maintenance_delta: Enum.sum_by(hours, & &1.maintenance_delta),
          net: Enum.sum_by(hours, & &1.net),
          inserted_at: now,
          updated_at: now
        })
      end)
      |> Enum.sort_by(&Map.take(&1, dimensions))

    conflict =
      from(h in InteractionHour,
        update: [
          set: [
            adds: h.adds + fragment("EXCLUDED.adds"),
            removes: h.removes + fragment("EXCLUDED.removes"),
            maintenance_delta: h.maintenance_delta + fragment("EXCLUDED.maintenance_delta"),
            net: h.net + fragment("EXCLUDED.net"),
            updated_at: ^now
          ]
        ]
      )

    Repo.insert_all(InteractionHour, days, conflict_target: dimensions, on_conflict: conflict)
  end

  @doc "保留覆盖五年窗口起点的检查点，只清理已有可靠覆盖的较旧记录。"
  def prune!(now, limit) when is_integer(limit) and limit > 0 do
    cutoff = Calendar.floor(Analysis.MetricArchive.cutoff(now), :week)
    ids = Repo.all(from(p in candidates(cutoff), limit: ^min(limit, 25), select: p.id))

    {pruned, busy?} =
      Enum.reduce_while(ids, {0, false}, fn id, {total, busy?} ->
        {count, locked?} = prune_target(id, cutoff, limit - total)
        result = {total + count, busy? or locked?}
        if total + count >= limit, do: {:halt, result}, else: {:cont, result}
      end)

    actions = prune_actions(limit - pruned)
    {pruned + actions, busy? or pruned + actions >= limit}
  end

  defp candidates(cutoff) do
    anchor =
      from(c in InteractionCheckpoint,
        where:
          c.article_id == parent_as(:progress).article_id and
            c.type == parent_as(:progress).type and c.emotion == parent_as(:progress).emotion and
            c.cutoff_at <= ^cutoff and c.cutoff_at <= parent_as(:progress).published_until,
        where:
          is_nil(parent_as(:progress).dirty_from) or
            c.cutoff_at <= parent_as(:progress).dirty_from,
        order_by: [desc: c.cutoff_at],
        limit: 1,
        select: %{cutoff_at: c.cutoff_at}
      )

    remaining_hours =
      from(h in InteractionHour,
        where:
          h.article_id == parent_as(:progress).article_id and h.type == parent_as(:progress).type and
            h.emotion == parent_as(:progress).emotion and
            h.bucket_started_at < parent_as(:anchor).cutoff_at,
        select: 1
      )

    remaining_checkpoints =
      from(c in InteractionCheckpoint,
        where:
          c.article_id == parent_as(:progress).article_id and c.type == parent_as(:progress).type and
            c.emotion == parent_as(:progress).emotion and
            c.cutoff_at < parent_as(:anchor).cutoff_at,
        select: 1
      )

    from(p in InteractionProgress,
      as: :progress,
      join: a in CMS.Model.Article,
      on: a.id == p.article_id,
      inner_lateral_join: c in subquery(anchor),
      as: :anchor,
      on: true,
      where: is_nil(p.retained_from) or p.retained_from <= c.cutoff_at,
      where:
        is_nil(p.retained_from) or p.retained_from < c.cutoff_at or
          exists(subquery(remaining_hours)) or exists(subquery(remaining_checkpoints)),
      order_by: [asc: c.cutoff_at, asc: p.id]
    )
  end

  defp prune_target(id, cutoff, limit) do
    article_id =
      Repo.one(from(p in InteractionProgress, where: p.id == ^id, select: p.article_id))

    with article_id when not is_nil(article_id) <-
           Repo.one(
             from(a in CMS.Model.Article,
               where: a.id == ^article_id,
               select: a.id,
               lock: "FOR KEY SHARE SKIP LOCKED"
             )
           ),
         %InteractionProgress{} = progress <-
           Repo.one(
             from(p in InteractionProgress, where: p.id == ^id, lock: "FOR UPDATE SKIP LOCKED")
           ),
         %InteractionCheckpoint{} = anchor <- retention_anchor(progress, cutoff) do
      pending =
        Repo.one(
          CMS.interaction_analysis_pending_query(
            progress.article_id,
            String.to_existing_atom(progress.type),
            progress.emotion
          )
        )

      if pending && DateTime.before?(pending, anchor.cutoff_at) do
        {0, false}
      else
        prune_covered(progress, anchor.cutoff_at, limit)
      end
    else
      nil -> {0, true}
    end
  end

  defp retention_anchor(progress, cutoff) do
    from(c in InteractionCheckpoint,
      where:
        c.article_id == ^progress.article_id and c.type == ^progress.type and
          c.emotion == ^progress.emotion and c.cutoff_at <= ^cutoff and
          c.cutoff_at <= ^progress.published_until,
      order_by: [desc: c.cutoff_at],
      limit: 1
    )
    |> then(fn query ->
      if progress.dirty_from do
        where(query, [c], c.cutoff_at <= ^progress.dirty_from)
      else
        query
      end
    end)
    |> then(fn query ->
      if progress.retained_from do
        where(query, [c], c.cutoff_at >= ^progress.retained_from)
      else
        query
      end
    end)
    |> Repo.one()
  end

  defp prune_covered(progress, floor, limit) do
    Repo.update_all(from(p in InteractionProgress, where: p.id == ^progress.id),
      set: [retained_from: floor]
    )

    hours =
      from(h in InteractionHour,
        where:
          h.article_id == ^progress.article_id and h.type == ^progress.type and
            h.emotion == ^progress.emotion and h.bucket_started_at < ^floor,
        order_by: [:bucket_started_at, :id]
      )

    checkpoints =
      from(c in InteractionCheckpoint,
        where:
          c.article_id == ^progress.article_id and c.type == ^progress.type and
            c.emotion == ^progress.emotion and c.cutoff_at < ^floor,
        order_by: [:cutoff_at, :id]
      )

    deleted_hours = delete_batch(InteractionHour, hours, limit)
    deleted_checkpoints = delete_batch(InteractionCheckpoint, checkpoints, limit - deleted_hours)
    {deleted_hours + deleted_checkpoints, Repo.exists?(hours) or Repo.exists?(checkpoints)}
  end

  defp delete_batch(_schema, _query, 0), do: 0

  defp delete_batch(schema, query, limit) do
    ids =
      Repo.all(from(row in query, select: row.id, limit: ^limit, lock: "FOR UPDATE SKIP LOCKED"))

    {count, _} = Repo.delete_all(from(row in schema, where: row.id in ^ids))
    count
  end

  defp prune_actions(0), do: 0

  defp prune_actions(limit) do
    source =
      from(e in subquery(CMS.interaction_source_identity_query()),
        where: e.id == parent_as(:action).event_id,
        select: 1
      )

    covered =
      from(p in InteractionProgress,
        where:
          p.article_id == parent_as(:action).article_id and p.type == parent_as(:action).type and
            p.emotion == parent_as(:action).emotion and
            parent_as(:action).occurred_at < p.retained_from,
        select: 1
      )

    ids =
      Repo.all(
        from(a in InteractionAction,
          as: :action,
          where: not is_nil(a.aggregated_at) and exists(subquery(covered)),
          where: not exists(subquery(source)),
          order_by: [a.occurred_at, a.event_id],
          limit: ^limit,
          select: a.event_id,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    {count, _} = Repo.delete_all(from(a in InteractionAction, where: a.event_id in ^ids))
    count
  end
end
