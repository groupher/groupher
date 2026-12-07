defmodule TicketFeedbackCapacity.Outbox do
  @moduledoc "在隔离压测中运行真实互动投递并核对后台结果。"
  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Messaging, PublicCache, Repo}
  alias CMS.Outbox.Event
  alias Messaging.Notices.Dedup

  @dispatcher CMS.Outbox.Dispatcher
  @events [
    "interaction.upvote_changed",
    "interaction.post_upvote_added",
    "interaction.post_upvote_removed"
  ]
  @preview_table :outbox_load_preview_calls
  def configure_cache_adapter do
    counter = :atomics.new(2, [])
    :persistent_term.put({__MODULE__, :cache}, counter)

    # 只替换发往外部 CDN 的 HTTP 响应。应用仍须实际生成、提交清理请求并处理返回。
    search = Application.fetch_env!(:groupher_server, :search_artiments)

    Application.put_env(
      :groupher_server,
      :search_artiments,
      Keyword.put(search, :queue, CMS.SearchArtiments.ObanQueue)
    )

    Application.put_env(:groupher_server, PublicCache.Cloudflare,
      zone_id: "isolated-benchmark",
      api_token: "in-process-test",
      req_options: [adapter: __MODULE__]
    )
  end

  def run(request) do
    counter = :persistent_term.get({__MODULE__, :cache})
    :atomics.add_get(counter, 1, 1)
    tag = :persistent_term.get({__MODULE__, :comment_tag}, nil)

    if tag && :binary.match(IO.iodata_to_binary(request.body), tag) != :nomatch do
      :atomics.add_get(counter, 2, 1)
    end

    {request, Req.Response.new(status: 200, body: %{"success" => true})}
  end

  defp purges(index), do: :atomics.get(:persistent_term.get({__MODULE__, :cache}), index)

  def start_worker do
    if Code.ensure_loaded?(@dispatcher) && function_exported?(@dispatcher, :start_link, 1) do
      case Process.whereis(@dispatcher) do
        nil -> {:ok, _} = apply(@dispatcher, :start_link, [[]])
        _pid -> :ok
      end

      :polled
    else
      :direct
    end
  end

  def before_run([post], community, clients, :full, duration)
      when length(clients) == 20 and duration >= 6_000 do
    events = for_post(post)
    await(events, System.monotonic_time(:millisecond) + 60_000)

    author =
      Repo.one!(
        from(a in CMS.Model.Article,
          join: u in assoc(a, :author),
          where: a.id == ^post.id,
          select: u.user_id
        )
      )

    inner_id =
      Repo.one!(
        from(b in CMS.Model.ArticleBinding,
          where: b.article_id == ^post.id and b.community_id == ^community.id,
          select: b.inner_id
        )
      )

    tag = PublicCache.Tags.comments(community.slug, :post, inner_id)
    :persistent_term.put({__MODULE__, :comment_tag}, Jason.encode!(tag))
    :ets.new(@preview_table, [:public, :named_table, :set])

    %{
      post: post.id,
      community: community.id,
      author: author,
      clients: Enum.map(clients, & &1.id),
      purges: purges(1),
      comment_purges: purges(2),
      comment_tag: tag,
      before: achievement(author),
      seed_events: Repo.aggregate(events, :count)
    }
  end

  def before_run(posts, _community, _clients, _mode, _duration) do
    ids = Enum.map(posts, & &1.id)
    events = from(e in Event, where: e.resource_id in ^ids and e.event in @events)
    await(events, System.monotonic_time(:millisecond) + 60_000)
    :ets.new(@preview_table, [:public, :named_table, :set])
    %{events: events}
  end

  def observe_preview(batch_id) do
    if :ets.whereis(@preview_table) != :undefined do
      :ets.update_counter(@preview_table, batch_id, 1, {batch_id, 0})
    end
  end

  def preview_counts do
    result = Map.new(:ets.tab2list(@preview_table))
    :ets.delete(@preview_table)
    result
  end

  defp for_post(%{id: id}) do
    from(e in Event, where: e.resource_id == ^id and e.event in @events)
  end

  defp await(q, deadline) do
    statuses =
      Repo.all(from(e in q, group_by: e.status, select: {e.status, count()})) |> Map.new()

    cond do
      Map.get(statuses, :failed, 0) > 0 ->
        raise "终态失败 #{inspect(statuses)}"

      Enum.all?(Map.keys(statuses), &(&1 == :done)) ->
        statuses

      System.monotonic_time(:millisecond) >= deadline ->
        raise "后台仍未排空 #{inspect(statuses)}"

      true ->
        Process.sleep(100)
        await(q, deadline)
    end
  end

  defp achievement(id) do
    Repo.one(
      from(s in Accounts.Model.Achievement,
        where: s.user_id == ^id,
        select: {s.articles_upvotes_count, s.reputation}
      )
    ) || {0, 0}
  end

  def after_run(%{events: query}, _results, _started, _duration) do
    await(query, System.monotonic_time(:millisecond) + 60_000)
  end

  def after_run(ctx, results, started, duration) do
    refs = fn kind ->
      ids = for s <- results, s.kind == kind, do: s.command_id

      Repo.all(
        from(r in CMS.Model.CommandReceipt, where: r.command_id in ^ids, select: r.operation_ref)
      )
    end

    add = refs.(:upvote)
    undo = refs.(:undo)
    comments = refs.(:comment)
    refs = add ++ undo

    q =
      from(e in Event,
        where: e.event in @events and e.resource_id == ^ctx.post and e.operation_ref in ^refs
      )

    waited = System.monotonic_time(:millisecond)
    statuses = await(q, waited + 60_000)
    wait_ms = System.monotonic_time(:millisecond) - waited
    rows = Repo.all(q)

    unless length(rows) == length(refs) &&
             MapSet.new(refs) == MapSet.new(rows, & &1.operation_ref) do
      raise "缺少或重复互动事件"
    end

    added_refs = MapSet.new(add)
    voted = Enum.filter(rows, &MapSet.member?(added_refs, &1.operation_ref))
    mode = if Code.ensure_loaded?(@dispatcher), do: :polled, else: :direct

    expected_event =
      if mode == :polled, do: "interaction.post_upvote_added", else: "interaction.upvote_changed"

    unless Enum.all?(voted, &(&1.event == expected_event)), do: raise("新增点赞事件种类错误")
    # 以生产数据中的完成时间判断，而非压测结束后手动调用 worker。
    cutoff = DateTime.add(started, duration, :millisecond)

    early =
      Enum.count(
        voted,
        &(DateTime.compare(&1.completed_at, DateTime.add(started, div(duration, 2), :millisecond)) ==
            :lt)
      )

    during = Enum.count(voted, &(DateTime.compare(&1.completed_at, cutoff) == :lt))
    removed_refs = MapSet.new(undo)
    removed = Enum.filter(rows, &MapSet.member?(removed_refs, &1.operation_ref))
    undo_keys = Enum.map(removed, &"outbox:#{&1.id}:notification")

    undo_notices =
      Repo.aggregate(
        from(n in Dedup, where: n.delivery_key in ^undo_keys and not is_nil(n.notice_id)),
        :count
      )

    undo_before_end = Enum.count(removed, &(DateTime.compare(&1.completed_at, cutoff) == :lt))

    undo_checkpoints =
      Enum.count(removed, fn event ->
        not is_nil(Map.get(event, :preview_requested_at)) and
          not is_nil(Map.get(event, :projections_applied_at)) and
          Map.get(event, :wakeup_pending) == false
      end)

    unless undo_notices == length(undo) and undo_before_end > 0 do
      raise "撤赞的通知或窗口内实际投递未对齐"
    end

    comment_checks = audit_comments(ctx, comments, cutoff)

    unless early > 0 && during > early, do: raise("真实后台在上下半场须完成投递")
    keys = Enum.map(voted, &"outbox:#{&1.id}:notification")

    notices =
      Repo.aggregate(
        from(n in Dedup, where: n.delivery_key in ^keys and not is_nil(n.notice_id)),
        :count
      )

    subs =
      Repo.aggregate(
        from(s in CMS.Model.CommunitySubscriber,
          where: s.community_id == ^ctx.community and s.user_id in ^ctx.clients
        ),
        :count
      )

    people =
      Repo.aggregate(
        from(s in Analysis.Model.ArticleParticipant,
          where: s.article_id == ^ctx.post and s.user_id in ^ctx.clients
        ),
        :count
      )

    {a, r} = achievement(ctx.author)
    {a0, r0} = ctx.before

    metric =
      Repo.aggregate(
        from(e in Analysis.Model.MetricEvent,
          where:
            e.operation_id in ^add and e.metric == :upvote_added and not is_nil(e.participant_key)
        ),
        :count
      )

    search_jobs =
      from(j in Oban.Job,
        where:
          j.queue == "search" and j.args["ref"] == ^ctx.post and
            j.args["action"] == "sync_article_metrics"
      )

    search_done = await_search(search_jobs, System.monotonic_time(:millisecond) + 60_000)

    checkpoints =
      if mode == :polled do
        Enum.count(voted, fn event ->
          not is_nil(Map.get(event, :preview_requested_at)) and
            not is_nil(Map.get(event, :projections_applied_at)) and
            Map.get(event, :wakeup_pending) == false
        end)
      else
        0
      end

    fields = %{
      undo_notifications: undo_notices,
      undo_attempts: Enum.frequencies_by(removed, & &1.attempts),
      undo_completed_in_window: undo_before_end,
      undo_checkpoints: undo_checkpoints,
      comments:
        Map.merge(comment_checks, %{
          cdn_tag: ctx.comment_tag,
          cdn_purges: purges(2) - ctx.comment_purges
        }),
      search_completed: search_done,
      checkpoints: checkpoints,
      mode: mode,
      successes: statuses,
      add: length(add),
      undo: length(undo),
      seed_events: ctx.seed_events,
      events_by_type: Enum.frequencies_by(rows, & &1.event),
      search_adapter: inspect(CMS.SearchArtiments.platform()),
      cdn_requests_this_interval: purges(1) - ctx.purges,
      notification_receipts: notices,
      subscribed_actors: subs,
      participant_actors: people,
      metric_with_participant: metric,
      achievement_delta: a - a0,
      reputation_delta: r - r0,
      calculated_reputation: length(add) * Accounts.Config.achieve_upvote_weight(),
      completed_in_first_half: early,
      completed_in_window: during,
      after_window_drain_ms: wait_ms,
      attempts: Enum.frequencies_by(voted, & &1.attempts),
      peak_completion_seconds:
        Enum.max(Enum.map(voted, &DateTime.diff(&1.completed_at, &1.inserted_at, :second)))
    }

    path = Path.join(System.fetch_env!("TICKET_FEEDBACK_PERF_OUTPUT"), "outbox-audit.json")
    File.write!(path, Jason.encode!(fields, pretty: true))

    unless search_done > 0 and purges(2) - ctx.comment_purges >= length(comments) and
             purges(1) - ctx.purges >= length(add) and
             (mode == :direct or checkpoints == length(add)) and notices == length(add) and
             subs == length(ctx.clients) and people == length(ctx.clients) and
             metric == length(add) and a - a0 == length(add) and
             r - r0 == fields.calculated_reputation do
      raise "投递后对账失败 #{inspect(fields)}"
    end

    fields
  end

  defp audit_comments(ctx, operation_refs, cutoff) do
    comment_events = ["comment.created", "comment.changed", "comment.post_created"]

    query =
      from(event in Event,
        where: event.operation_ref in ^operation_refs and event.event in ^comment_events
      )

    await(query, System.monotonic_time(:millisecond) + 90_000)
    events = Repo.all(query)
    grouped = Enum.group_by(events, & &1.event)
    types = Map.new(grouped, fn {name, rows} -> {name, length(rows)} end)
    expected = MapSet.new(operation_refs)
    intents = Map.get(grouped, "comment.post_created", [])

    names =
      if intents == [], do: ["comment.created", "comment.changed"], else: ["comment.post_created"]

    unless MapSet.new(names) == MapSet.new(Map.keys(grouped)) do
      raise "评论创建投递类型混用 #{inspect(types)}"
    end

    for name <- names do
      rows = Map.fetch!(grouped, name)

      unless length(rows) == MapSet.size(expected) and
               MapSet.new(rows, & &1.operation_ref) == expected do
        raise "评论事件缺失或重复 #{name}: #{inspect(types)}"
      end
    end

    completed_in_window =
      Map.new(grouped, fn {name, rows} ->
        {name, Enum.count(rows, &(DateTime.compare(&1.completed_at, cutoff) == :lt))}
      end)

    review_rows =
      Repo.all(
        from(r in CMS.Model.ArtimentReview,
          where: r.operation_ref in ^operation_refs and r.target_type == :comment,
          select: {r.id, r.operation_ref, r.community_id}
        )
      )

    unless Enum.all?(Enum.group_by(review_rows, &elem(&1, 1)), fn {_, rows} ->
             Enum.sort(Enum.map(rows, &elem(&1, 2))) == Enum.sort([nil, ctx.community])
           end) and length(review_rows) == 2 * length(operation_refs) do
      raise "系统和社区审核申请不成对"
    end

    intent_stats =
      if intents == [] do
        nil
      else
        audit_comment_intents(ctx, intents, review_rows)
      end

    review_ids = Enum.map(review_rows, &elem(&1, 0))

    review_events =
      Repo.all(
        from(e in Event,
          where: e.event == "cms.artiment_review" and e.operation_ref in ^operation_refs,
          select: {e.id, e.resource_id}
        )
      )

    unless MapSet.new(review_ids) == MapSet.new(review_events, &elem(&1, 1)) and
             length(review_ids) == length(review_events) do
      raise "审核申请与审核事件未对齐"
    end

    review_jobs =
      scheduled_reviews(
        Enum.map(review_events, &elem(&1, 0)),
        System.monotonic_time(:millisecond) + 30_000
      )

    facts =
      Repo.one!(
        from(c in CMS.Model.Comment,
          where: c.article_id == ^ctx.post,
          select:
            {count(), count(c.author_id, :distinct), count(c.floor, :distinct),
             count(c.inner_id, :distinct)}
        )
      )

    {count, people, floors, locators} = facts

    {summary_count, summary_people} =
      Repo.one!(
        from(s in CMS.Model.ArticleStats,
          where: s.article_id == ^ctx.post and s.thread == :post,
          select: {s.comments_count, s.comments_participants_count}
        )
      )

    unless count == length(operation_refs) and count == summary_count and
             people == length(ctx.clients) and summary_people == people and floors == count and
             locators == count and Enum.all?(completed_in_window, fn {_, n} -> n > 0 end) do
      raise "评论事实、楼层、人数或投递对账失败 #{inspect({facts, summary_count, summary_people, completed_in_window})}"
    end

    %{
      count: count,
      distinct_users: people,
      distinct_floors: floors,
      distinct_locators: locators,
      summary_count: summary_count,
      summary_users: summary_people,
      events: types,
      intent: intent_stats,
      review_requests: length(review_rows),
      review_jobs: review_jobs,
      completed_in_window: completed_in_window,
      attempts: Enum.frequencies_by(events, & &1.attempts)
    }
  end

  defp audit_comment_intents(ctx, intents, review_rows) do
    reviews_by_ref = Enum.group_by(review_rows, &elem(&1, 1), &elem(&1, 0))

    comments =
      Repo.all(
        from(c in CMS.Model.Comment,
          where: c.article_id == ^ctx.post,
          select: {c.id, c.author_id}
        )
      )
      |> Map.new()

    unless MapSet.new(intents, & &1.data["comment_id"]) == MapSet.new(Map.keys(comments)) do
      raise "根事件与本轮评论未一一对应"
    end

    Enum.each(intents, fn event ->
      data = event.data
      actor_id = Map.fetch!(comments, data["comment_id"])

      unless event.resource_type == "article" and event.resource_id == ctx.post and
               data["actor_id"] == actor_id and data["community_id"] == ctx.community and
               not is_nil(event.projections_applied_at) and not event.wakeup_pending and
               Enum.sort(data["review_ids"]) ==
                 Enum.sort(Map.fetch!(reviews_by_ref, event.operation_ref)) do
        raise "已提交的评论与异步投递载荷未对齐 #{event.operation_ref}"
      end
    end)

    ages =
      intents |> Enum.map(&DateTime.diff(&1.completed_at, &1.inserted_at, :second)) |> Enum.sort()

    %{
      checkpoints: length(intents),
      count_changes: Enum.count(intents, & &1.data["count_changed"]),
      distinct_revisions:
        intents |> Enum.map(& &1.data["comments_revision"]) |> Enum.uniq() |> length(),
      ticket_changes: Enum.count(intents, & &1.data["ticket_changed"]),
      p95_completion_age_seconds: Enum.at(ages, ceil(length(ages) * 0.95) - 1),
      max_completion_age_seconds: List.last(ages)
    }
  end

  defp scheduled_reviews(ids, deadline) do
    job_ids =
      Repo.all(
        from(j in Oban.Job,
          where: j.queue == "cms_review" and j.worker == "GroupherServer.Jobs.CMSArtimentReview",
          select: j.args["event_id"]
        ),
        prefix: Oban.config().prefix
      )

    expected = MapSet.new(ids)
    selected = Enum.filter(job_ids, &MapSet.member?(expected, &1))

    cond do
      length(selected) == length(ids) and MapSet.new(selected) == expected ->
        length(selected)

      System.monotonic_time(:millisecond) >= deadline ->
        raise "审核事件未各自进入一次队列"

      true ->
        Process.sleep(100)
        scheduled_reviews(ids, deadline)
    end
  end

  defp await_search(q, deadline) do
    statuses =
      Repo.all(from(j in q, group_by: j.state, select: {j.state, count()}),
        prefix: Oban.config().prefix
      )
      |> Map.new()

    cond do
      Map.keys(statuses) == ["completed"] ->
        Map.fetch!(statuses, "completed")

      System.monotonic_time(:millisecond) >= deadline ->
        raise "搜索投递未完成 #{inspect(statuses)}"

      true ->
        Process.sleep(100)
        await_search(q, deadline)
    end
  end
end
