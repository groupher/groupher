defmodule GroupherServer.Analysis.HourlySnapshots do
  @moduledoc """
  保存文章点赞和各表情的 UTC 小时末值，查询时补齐安静的小时。

      CMS 提交原始事件 -> Analysis 按小时选出最高版本 -> 按文章授权的期末曲线
  """

  import Ecto.Query

  alias GroupherServer.{Analysis, CMS, Repo}

  alias Analysis.Model.{
    ArticleHourlySnapshot,
    ArticleUpvoteBaseline,
    ArticleEmotionBaseline,
    MetricEvent
  }

  alias Analysis.ArticleInsights.Calendar
  alias Helper.Datetime

  @key [:article_id, :article_type, :metric, :bucket_started_at]

  defp series_key(%{metric: action, emotion: emotion})
       when action in [:emotion_added, :emotion_removed] and is_binary(emotion) do
    "emotion:" <> emotion
  end

  defp series_key(%{metric: action}) when action in [:upvote_added, :upvote_removed], do: "upvote"

  @doc "在消费事务中按小时合并已领取的事件；保存末值与确认事件一起提交。"
  def publish!(events) do
    grouped =
      events
      |> Enum.reject(&is_nil(&1.total_after))
      |> Enum.group_by(
        &{&1.article_id, &1.article_type, series_key(&1), hour_start(&1.occurred_at)}
      )

    baselines =
      for {key, entries} <- Enum.group_by(Map.keys(grouped), &elem(&1, 2)), into: %{} do
        ids = Enum.map(entries, &elem(&1, 0))
        query = baseline_query(key)

        rows =
          Repo.all(
            from(b in subquery(query), where: b.article_id in ^ids and not is_nil(b.observed_at))
          )

        {key, Map.new(rows, &{&1.article_id, &1})}
      end

    grouped
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.each(fn {{id, thread, key, bucket}, entries} ->
      scope = %{article_id: id, article_type: thread, metric: key, bucket_started_at: bucket}
      versions = Enum.map(entries, &{&1.interaction_revision, &1.total_after})
      baseline = get_in(baselines, [key, id])
      validate_versions!(versions, baseline, scope)
      {revision, total} = Enum.max(versions)

      row =
        Map.merge(scope, %{
          total_after: total,
          interaction_revision: revision,
          candidate_total: total,
          candidate_revision: revision,
          pending_count: 0
        })

      case Repo.insert_all(ArticleHourlySnapshot, [row],
             on_conflict: :nothing,
             conflict_target: @key
           ) do
        {1, _} -> {:ok, :pass}
        {0, _} -> merge_hour!(scope, versions, baseline)
      end
    end)

    {:ok, :pass}
  end

  defp merge_hour!(scope, versions, baseline) do
    query = from(s in ArticleHourlySnapshot, where: ^Map.to_list(scope), lock: "FOR UPDATE")
    saved = Repo.one!(query)
    check_older_versions!(scope, versions, saved.interaction_revision)

    # A candidate recorded before cutover may be the only copy of a change
    # whose community binding was subsequently removed.
    versions =
      [
        {saved.candidate_revision, saved.candidate_total},
        {saved.interaction_revision, saved.total_after} | versions
      ]
      |> Enum.reject(fn {revision, _} -> is_nil(revision) end)

    if saved.conflict, do: raise_conflict!(scope)
    validate_versions!(versions, baseline, scope)
    {revision, total} = Enum.max(versions)

    if saved.interaction_revision != revision or saved.pending_count != 0 do
      Repo.update_all(from(s in ArticleHourlySnapshot, where: s.id == ^saved.id),
        set: [
          interaction_revision: revision,
          total_after: total,
          candidate_revision: revision,
          candidate_total: total,
          pending_count: 0
        ]
      )
    end

    {:ok, :pass}
  end

  # 乱序到达的旧版本可能已被更高版本覆盖。按仍在保留期内的已消费事件核对。
  defp check_older_versions!(_scope, _versions, nil), do: {:ok, :pass}

  defp check_older_versions!(scope, versions, published_revision) do
    older = for {revision, _} <- versions, revision < published_revision, do: revision

    if older != [] do
      ending = DateTime.add(scope.bucket_started_at, 1, :hour)

      observed =
        from(e in MetricEvent,
          where:
            e.article_id == ^scope.article_id and e.article_type == ^scope.article_type and
              not is_nil(e.aggregated_at) and e.occurred_at >= ^scope.bucket_started_at and
              e.occurred_at < ^ending and e.interaction_revision in ^older,
          select: {e.interaction_revision, e.total_after}
        )
        |> for_metric(scope.metric)
        |> Repo.all()

      validate_versions!(versions ++ observed, nil, scope)
    end

    {:ok, :pass}
  end

  defp for_metric(query, "upvote") do
    where(query, [e], e.metric in [:upvote_added, :upvote_removed])
  end

  defp for_metric(query, "emotion:" <> emotion) do
    where(query, [e], e.metric in [:emotion_added, :emotion_removed] and e.emotion == ^emotion)
  end

  defp validate_versions!(versions, baseline, scope) do
    versions =
      if baseline,
        do: [{baseline.interaction_revision, baseline.total_after} | versions],
        else: versions

    Enum.reduce(versions, %{}, fn {revision, total}, seen ->
      case Map.fetch(seen, revision) do
        {:ok, ^total} -> seen
        :error -> Map.put(seen, revision, total)
        {:ok, _other} -> raise_conflict!(scope)
      end
    end)
  end

  defp raise_conflict!(scope) do
    raise "conflicting #{scope.metric} totals for article #{scope.article_id} in #{scope.bucket_started_at}"
  end

  @doc "发布切换前已登记但原始事件已随绑定删除的小时末值。"
  def publish_detached!(limit) do
    pending =
      from(e in MetricEvent,
        where:
          is_nil(e.aggregated_at) and not is_nil(e.total_after) and
            e.article_id == parent_as(:snapshot).article_id and
            ((parent_as(:snapshot).metric == "upvote" and
                e.metric in [:upvote_added, :upvote_removed]) or
               (e.metric in [:emotion_added, :emotion_removed] and
                  fragment("'emotion:' || ?", e.emotion) == parent_as(:snapshot).metric)) and
            e.occurred_at >= parent_as(:snapshot).bucket_started_at and
            e.occurred_at < datetime_add(parent_as(:snapshot).bucket_started_at, 1, "hour"),
        select: 1
      )

    ids =
      Repo.all(
        from(s in ArticleHourlySnapshot,
          as: :snapshot,
          where: s.pending_count > 0 and not s.conflict and not exists(subquery(pending)),
          order_by: s.id,
          limit: ^limit,
          lock: "FOR UPDATE SKIP LOCKED",
          select: s.id
        )
      )

    # 取得行锁后用新语句的视图复查。等待行锁期间刚提交的事件须保留待办。
    {count, _} =
      Repo.update_all(
        from(s in ArticleHourlySnapshot,
          as: :snapshot,
          where: s.id in ^ids and not exists(subquery(pending)),
          update: [
            set: [
              pending_count: 0,
              total_after: s.candidate_total,
              interaction_revision: s.candidate_revision
            ]
          ]
        ),
        []
      )

    {:ok, count}
  end

  @doc "每批在同一读取快照中取得旧文章的赞数、版本和观测时间。已完成的基准不会重新初始化。"
  def observe_baselines!(limit) do
    rows =
      Repo.all(
        from(b in ArticleUpvoteBaseline,
          where: is_nil(b.observed_at),
          order_by: [b.article_type, b.article_id],
          limit: ^limit,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    for {thread, entries} <- Enum.group_by(rows, & &1.article_type) do
      {:ok, info} = CMS.artiment_matcher_match_interaction(thread)
      ids = Enum.map(entries, & &1.article_id)

      observations =
        from(b in ArticleUpvoteBaseline,
          left_join: reaction in ^info.reaction_info_model,
          on: reaction.article_id == b.article_id,
          where: b.article_id in ^ids,
          select: %{
            article_id: b.article_id,
            article_type: b.article_type,
            total_after: coalesce(reaction.upvotes_count, 0),
            interaction_revision: coalesce(reaction.interaction_revision, 0),
            observed_at:
              type(fragment("date_trunc('second', statement_timestamp())"), :utc_datetime)
          }
        )

      Repo.insert_all(ArticleUpvoteBaseline, observations,
        conflict_target: [:article_id],
        on_conflict: {:replace, [:total_after, :interaction_revision, :observed_at]}
      )
    end

    {:ok, length(rows)}
  end

  @doc "从同一数据库视图读取期初、窗口内末值、待办和观测时间，按 UTC 小时返回指标状态。"
  def series(article, range) do
    with {:ok, {values, []}} <- read_series(article, range, ["upvote"], nil) do
      {:ok, Map.fetch!(values, "upvote")}
    end
  end

  @doc "以同一条语句读取绑定动作与整篇快照，每个动作维度只与所属小时的一行快照配对。"
  def series_with_counts(article, range, counts_query) do
    with {:ok, {values, rows}} <- read_series(article, range, ["upvote"], counts_query) do
      {:ok, {Map.fetch!(values, "upvote"), rows}}
    end
  end

  @doc "在同一视图读取所选末值与动作。动作仅与第一条序列配对，避免多个指标重复计数。"
  def read_series(article, range, [first | rest], count_query) do
    first_query = series_query(article, range, first, count_query)

    query =
      Enum.reduce(rest, first_query, fn key, query ->
        other = series_query(article, range, key, nil)
        union_all(query, ^other)
      end)

    rows = Repo.all(query)
    counts = for {_, _, _, _, _, %{bucket_started_at: %DateTime{}} = count} <- rows, do: count

    observations =
      for {key, created, baseline, snapshot, as_of, _} <- rows,
          not is_nil(created),
          do: {key, {created, baseline, snapshot, as_of}}

    by_key = Enum.group_by(observations, &elem(&1, 0), &elem(&1, 1))

    Enum.reduce_while([first | rest], {:ok, {%{}, counts}}, fn key, {:ok, {values, counts}} ->
      case render(Enum.uniq(Map.get(by_key, key, [])), range, key) do
        {:ok, points} -> {:cont, {:ok, {Map.put(values, key, points), counts}}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp series_query(article, range, key, count_query) do
    observations = observations_query(article, range, key)
    # 即使不读动作，保持各序列 UNION 分支的投影类型相同。
    counts =
      count_query ||
        from(r in Analysis.Model.ArticleHourlyMetric,
          where: false,
          select: %{
            bucket_started_at: r.bucket_started_at,
            metric: r.metric,
            actor_type: r.actor_type,
            is_authenticated: r.is_authenticated,
            policy_version: r.policy_version,
            value: r.value
          }
        )

    from([article, baseline, snapshot] in observations,
      full_join: count in subquery(counts),
      on: count.bucket_started_at == snapshot.bucket_started_at,
      select:
        {type(^key, :string), article.inserted_at, baseline, snapshot,
         type(fragment("date_trunc('second', statement_timestamp())"), :utc_datetime), count}
    )
  end

  defp baseline_query("upvote") do
    from(b in ArticleUpvoteBaseline,
      select: %{
        article_id: b.article_id,
        observed_at: b.observed_at,
        interaction_revision: b.interaction_revision,
        total_after: b.total_after
      }
    )
  end

  defp baseline_query("emotion:" <> emotion) do
    from(b in ArticleEmotionBaseline,
      select: %{
        article_id: b.article_id,
        observed_at: b.observed_at,
        interaction_revision: b.interaction_revision,
        total_after:
          type(fragment("COALESCE((? ->> ?)::bigint, 0)", b.totals, ^emotion), :integer)
      }
    )
  end

  defp observations_query(article, %{from: first, to: ending}, key) do
    saved =
      from(s in ArticleHourlySnapshot,
        where:
          s.article_id == ^article.id and s.article_type == ^article.thread and s.metric == ^key
      )
      |> window_and_anchor(first, ending)

    pending = pending_hours(article, key, first, ending)

    selected =
      from(s in subquery(saved),
        full_join: p in subquery(pending),
        on: s.bucket_started_at == p.bucket_started_at,
        select: %{
          bucket_started_at: coalesce(s.bucket_started_at, p.bucket_started_at),
          pending:
            not is_nil(p.bucket_started_at) or coalesce(s.pending_count, 0) > 0 or
              coalesce(s.conflict, false),
          total_after: s.total_after,
          interaction_revision: s.interaction_revision,
          candidate_total: s.candidate_total,
          candidate_revision: s.candidate_revision,
          event_total: p.total_after,
          event_revision: p.interaction_revision
        }
      )

    # 先限定文章再与动作做 FULL JOIN，否则 WHERE 会滤掉只有动作的小时。
    identity =
      from(a in CMS.Model.Article,
        where: a.id == ^article.id,
        select: %{id: a.id, inserted_at: a.inserted_at}
      )

    baseline = baseline_query(key)

    from(a in subquery(identity),
      left_join: b in subquery(baseline),
      on: a.id == b.article_id,
      left_join: s in subquery(selected),
      on: true
    )
  end

  defp window_and_anchor(query, first, ending) do
    anchor =
      from(s in query,
        where: s.bucket_started_at < ^first,
        order_by: [desc: s.bucket_started_at],
        limit: 1
      )

    window =
      from(s in query, where: s.bucket_started_at >= ^first and s.bucket_started_at < ^ending)

    union_all(window, ^anchor)
  end

  defp pending_hours(article, key, first, ending) do
    events =
      from(e in MetricEvent,
        where:
          e.article_id == ^article.id and e.article_type == ^article.thread and
            is_nil(e.aggregated_at) and not is_nil(e.total_after) and e.occurred_at < ^ending
      )

    events = for_metric(events, key)

    # 用发生时间索引找到窗口前最后一个有待办的小时，只读该小时及窗口内的事件。
    anchor =
      from(e in events,
        where: e.occurred_at < ^first,
        order_by: [desc: e.occurred_at],
        limit: 1,
        select: type(fragment("date_trunc('hour', ?)", e.occurred_at), :utc_datetime)
      )

    from(e in events,
      where: e.occurred_at >= coalesce(subquery(anchor), type(^first, :utc_datetime)),
      select: %{
        bucket_started_at: type(fragment("date_trunc('hour', ?)", e.occurred_at), :utc_datetime),
        total_after: e.total_after,
        interaction_revision: e.interaction_revision
      }
    )
    |> subquery()
    |> distinct([p], p.bucket_started_at)
    |> order_by([p], desc: p.interaction_revision)
  end

  defp render(rows, %{to: to} = range, key) do
    case rows do
      [] ->
        {:error, CMS.resource_not_found_error("article not found")}

      [{created_at, baseline, _, as_of} | _] ->
        points = for {_, _, %{bucket_started_at: %DateTime{}} = row, _} <- rows, do: row

        {prior, within} =
          Enum.split_with(points, &DateTime.before?(&1.bucket_started_at, range.from))

        anchor = Enum.max_by(prior, & &1.bucket_started_at, DateTime, fn -> nil end)
        points = if anchor, do: [anchor | within], else: within

        if baseline_conflict?(baseline, points, to) do
          {:error, conflict_error(key)}
        else
          {:ok, series_points(points, created_at, baseline, as_of, range)}
        end
    end
  end

  defp conflict_error("upvote"), do: :conflicting_upvote_snapshot
  defp conflict_error("emotion:" <> _), do: :conflicting_emotion_snapshot

  defp baseline_conflict?(%{observed_at: %DateTime{} = observed} = baseline, rows, to) do
    DateTime.before?(observed, to) and
      Enum.any?(rows, fn row ->
        (row.interaction_revision == baseline.interaction_revision and
           row.total_after != baseline.total_after) or
          (row.candidate_revision == baseline.interaction_revision and
             row.candidate_total != baseline.total_after) or
          (row.event_revision == baseline.interaction_revision and
             row.event_total != baseline.total_after)
      end)
  end

  defp baseline_conflict?(_baseline, _rows, _to), do: false

  defp series_points(points, created_at, baseline, as_of, range) do
    initial =
      case baseline do
        # LEFT JOIN 的 map 形状仍然存在，用主键区分存量待观测与新文章。
        %{article_id: id} = row when not is_nil(id) ->
          {row.observed_at, row.interaction_revision, row.total_after}

        _ ->
          {created_at, 0, 0}
      end

    interval = Map.get(range, :interval, :hour)

    cutoff =
      if interval == :hour do
        Datetime.shift(as_of, months: -Analysis.Config.hourly_metric_retention_months())
      else
        max_long_boundary(range, as_of)
      end

    sorted = Enum.sort_by(points, & &1.bucket_started_at, DateTime)

    Calendar.buckets(range)
    |> Enum.map_reduce({nil, sorted}, fn start, {previous, remaining} ->
      ending = Calendar.shift(start, interval, 1)

      {within, after_period} =
        Enum.split_while(remaining, &DateTime.before?(&1.bucket_started_at, ending))

      latest = List.last(within, previous)
      {status, value} = point(latest, initial, ending, cutoff, as_of)
      {{start, %{value: value, status: status, as_of: as_of}}, {latest, after_period}}
    end)
    |> elem(0)
    |> Map.new()
  end

  defp max_long_boundary(range, now) do
    earliest = Analysis.MetricArchive.cutoff(now)
    Enum.max_by([Map.get(range, :coverage_from, earliest), earliest], &DateTime.to_unix/1)
  end

  defp point(latest, {observed, version, initial}, ending, cutoff, as_of) do
    baseline? = not is_nil(observed) and DateTime.before?(observed, ending)

    cond do
      DateTime.after?(ending, as_of) ->
        {:partial, nil}

      not DateTime.after?(ending, cutoff) ->
        {:unknown, nil}

      latest && latest.pending ->
        {:partial, nil}

      baseline? and (is_nil(latest) or version > latest.interaction_revision) ->
        {:complete, initial}

      latest ->
        {:complete, latest.total_after}

      true ->
        {:unknown, nil}
    end
  end

  @doc "保留每篇文章在保留窗口起点前的最近发布值，分批清理其余已过期快照。"
  def prune!(cutoff, limit) do
    ids =
      Repo.all(
        from(s in expired_rows(cutoff),
          order_by: [s.bucket_started_at, s.id],
          limit: ^limit,
          select: s.id,
          lock: "FOR UPDATE SKIP LOCKED"
        )
      )

    {count, _} = Repo.delete_all(from(s in ArticleHourlySnapshot, where: s.id in ^ids))
    count
  end

  @doc "检查是否还有可清理的小时快照，包括其他事务暂时锁住的行。"
  def expired?(cutoff), do: Repo.exists?(expired_rows(cutoff))

  defp expired_rows(cutoff) do
    long_boundary =
      Analysis.MetricArchive.cutoff(DateTime.utc_now(:second))
      |> Helper.Datetime.beginning_of_day()

    newer =
      from(n in ArticleHourlySnapshot,
        where:
          n.article_id == parent_as(:old).article_id and
            n.article_type == parent_as(:old).article_type and
            n.metric == parent_as(:old).metric and
            n.bucket_started_at > parent_as(:old).bucket_started_at and
            n.bucket_started_at < ^hour_start(cutoff) and n.pending_count == 0 and
            (n.bucket_started_at < ^long_boundary or
               fragment(
                 "date_trunc('day', ?) = date_trunc('day', ?)",
                 n.bucket_started_at,
                 parent_as(:old).bucket_started_at
               )),
        select: 1
      )

    from(s in ArticleHourlySnapshot,
      as: :old,
      where:
        s.pending_count == 0 and s.bucket_started_at < ^hour_start(cutoff) and
          exists(subquery(newer))
    )
  end

  defp hour_start(datetime), do: DateTime.from_unix!(div(DateTime.to_unix(datetime), 3600) * 3600)
end
