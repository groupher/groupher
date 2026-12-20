defmodule GroupherServer.Analysis.InteractionSnapshots do
  @moduledoc """
  从最近有效检查点与 UTC 小时净变化计算 互动关系末值，未完整入账时返回 partial。

      Period checkpoint + bounded hour delta + pending coverage -> authorized trend
  """

  import Ecto.Query
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.ArticleInsights.Calendar

  alias Analysis.Model.{
    ArticleHourlyMetric,
    InteractionCheckpoint,
    InteractionHour,
    InteractionProgress
  }

  alias CMS.Model.Article
  alias Helper.Datetime

  @doc "在同一数据库视图读累计趋势与可选的绑定动作。"
  def read_series(article, range, count_query, type \\ :upvote, emotion \\ "fixed") do
    type_string = Atom.to_string(type)
    first = range.from
    last = range.to
    lower = DateTime.add(first, -168, :hour)
    pre_bucket = DateTime.add(first, -1, :second)
    interval = Atom.to_string(Map.get(range, :interval, :hour))

    anchors =
      from(c in InteractionCheckpoint,
        where:
          c.article_id == ^article.id and c.type == ^type_string and c.emotion == ^emotion and
            c.cutoff_at <= ^first,
        order_by: [desc: c.cutoff_at],
        limit: 1
      )

    anchor_time = from(c in anchors, select: c.cutoff_at)

    hours =
      from(h in InteractionHour,
        where: h.article_id == ^article.id and h.type == ^type_string and h.emotion == ^emotion
      )

    uncovered =
      from(h in hours,
        where:
          h.bucket_started_at < ^lower and
            h.bucket_started_at >=
              coalesce(subquery(anchor_time), type(^DateTime.from_unix!(0), :utc_datetime)),
        select: 1
      )

    buckets =
      from(h in hours,
        where:
          h.bucket_started_at >= ^lower and h.bucket_started_at < ^last and
            h.bucket_started_at >= coalesce(subquery(anchor_time), type(^lower, :utc_datetime)),
        select: %{
          bucket:
            type(
              fragment(
                "CASE WHEN ? < ? THEN ? ELSE date_trunc(?, ?) END",
                h.bucket_started_at,
                ^first,
                ^pre_bucket,
                ^interval,
                h.bucket_started_at
              ),
              :utc_datetime
            ),
          net: h.net
        }
      )

    deltas =
      from(b in subquery(buckets),
        group_by: b.bucket,
        select: %{bucket: b.bucket, net: type(sum(b.net), :integer)}
      )

    pending = CMS.interaction_analysis_pending_query(article.id, type, emotion)

    retained_floor =
      from(p in InteractionProgress,
        where: p.article_id == ^article.id and p.type == ^type_string and p.emotion == ^emotion,
        select: p.retained_from
      )

    week_boundary = Calendar.floor(DateTime.utc_now(:second), :week)

    dirty =
      from(p in InteractionProgress,
        where:
          p.article_id == ^article.id and p.type == ^type_string and p.emotion == ^emotion and
            p.dirty_from < ^week_boundary,
        select: p.dirty_from
      )

    counts =
      count_query ||
        from(h in ArticleHourlyMetric,
          where: false,
          select: %{
            bucket_started_at: h.bucket_started_at,
            metric: h.metric,
            actor_type: h.actor_type,
            is_authenticated: h.is_authenticated,
            policy_version: h.policy_version,
            value: h.value
          }
        )

    article_query = from(a in Article, where: a.id == ^article.id)

    rows =
      Repo.all(
        from(a in subquery(article_query),
          left_join: anchor in subquery(anchors),
          on: true,
          left_join: delta in subquery(deltas),
          on: true,
          full_join: count in subquery(counts),
          on: count.bucket_started_at == delta.bucket,
          select:
            {a.inserted_at, coalesce(anchor.total, 0), delta.bucket, delta.net,
             type(fragment("LEAST(?, ?)", subquery(pending), subquery(dirty)), :utc_datetime),
             type(fragment("date_trunc('second', statement_timestamp())"), :utc_datetime),
             exists(subquery(uncovered)), subquery(retained_floor), count}
        )
      )

    action_rows =
      for {_, _, _, _, _, _, _, _, %{bucket_started_at: %DateTime{}} = row} <- rows, do: row

    observations =
      for {created, anchor, bucket, net, pending_from, as_of, missing, floor, _} <- rows,
          not is_nil(created),
          do: {created, anchor, bucket, net, pending_from, as_of, missing, floor}

    case Enum.uniq(observations) do
      [] -> {:error, :interaction_statistics_target_missing}
      observed -> {:ok, {render(observed, range), action_rows}}
    end
  end

  defp render([{created, anchor, _, _, pending, as_of, missing, floor} | _] = rows, range) do
    as_of = normalize_time(as_of)
    interval = Map.get(range, :interval, :hour)

    cutoff =
      if interval == :hour,
        do: Datetime.shift(as_of, months: -Analysis.Config.hourly_metric_retention_months()),
        else: Analysis.MetricArchive.cutoff(as_of)

    cutoff = if floor && DateTime.after?(floor, cutoff), do: floor, else: cutoff

    deltas = for {_, _, %DateTime{} = bucket, net, _, _, _, _} <- rows, do: {bucket, net || 0}

    {baseline, within} =
      Enum.split_with(deltas, fn {bucket, _} -> DateTime.before?(bucket, range.from) end)

    total = anchor + Enum.sum(Enum.map(baseline, &elem(&1, 1)))
    by_bucket = Map.new(within)

    Calendar.buckets(range)
    |> Enum.map_reduce(total, fn start, previous ->
      ending = Calendar.shift(start, interval, 1)
      value = previous + Map.get(by_bucket, start, 0)

      {status, exposed} =
        cond do
          DateTime.after?(ending, as_of) ->
            {:partial, nil}

          not DateTime.after?(ending, cutoff) or not DateTime.after?(ending, created) ->
            {:unknown, nil}

          missing or (not is_nil(pending) and DateTime.before?(pending, ending)) or value < 0 ->
            {:partial, nil}

          true ->
            {:complete, value}
        end

      {{start, %{status: status, value: exposed, as_of: as_of}}, value}
    end)
    |> elem(0)
    |> Map.new()
  end

  defp normalize_time(%DateTime{} = date), do: date
  defp normalize_time(%NaiveDateTime{} = date), do: DateTime.from_naive!(date, "Etc/UTC")
end
