defmodule GroupherServer.Analysis.Participation.Query do
  @moduledoc """
  从小时维度按账号取并集，名单额外要求当前仍存在、当前查询者可展示的事实。

      文章统计权限 -> 历史人数
      文章名单权限 -> 当前有效事实 -> 可披露账号去重 -> 签名游标
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}
  alias CMS.Gate.Context.Scope
  alias CMS.Model.{Article, ArticleUpvote, ArticleUserEmotion, Comment}

  alias Analysis.Model.{
    ArticleParticipant,
    ArticleParticipationFact,
    ArticleParticipationHour,
    ArticleParticipationSummary
  }

  alias Analysis.ArticleInsights.Calendar
  alias Accounts.Model.User
  alias Helper.Datetime
  alias Helper.ORM.Pagi
  alias Helper.ORM.Pagi.{Order, Page}

  @doc "同一查询批量读取累计人数，未出现过互动的新文章为零。"
  def public_summaries(ids) when is_list(ids) do
    rows =
      Repo.all(
        from(a in Article,
          left_join: s in ArticleParticipationSummary,
          on: s.article_id == a.id,
          where: a.id in ^ids,
          select:
            {a.id,
             %{
               count: coalesce(s.count, 0),
               coverage_from: coalesce(s.coverage_from, a.inserted_at)
             }}
        )
      )

    {:ok, Map.new(rows)}
  end

  @doc "单次查询计算所选范围的总人数、互动方式和各表情人数。"
  def counts(%Article{} = article, opts) do
    with {:ok, scope} <- range(article, opts),
         {:ok, periods} <- periods(scope, opts[:interval]) do
      q = scoped(ArticleParticipationHour, scope)
      overall = buckets_query(q, dynamic([_r], type(^nil, :utc_datetime)))

      query =
        if periods do
          unit = Atom.to_string(periods.interval)
          period = dynamic([r], type(fragment("date_trunc(?, ?)", ^unit, r.hour), :utc_datetime))
          by_period = buckets_query(q, period)
          union_all(overall, ^by_period)
        else
          overall
        end

      counts =
        Repo.all(query)
        |> Enum.group_by(& &1.bucket)
        |> Map.new(fn {bucket, rows} -> {bucket, summarize(rows)} end)

      items =
        if periods do
          for period <- Calendar.buckets(periods) do
            counts
            |> Map.get(period, empty_counts())
            |> Map.merge(%{
              bucket_started_at: period,
              bucket_ended_at: Calendar.shift(period, periods.interval, 1)
            })
          end
        else
          []
        end

      {:ok, counts |> Map.get(nil, empty_counts()) |> Map.put(:items, items)}
    end
  end

  defp periods(_scope, nil), do: {:ok, nil}

  defp periods(scope, interval) do
    Calendar.range(from: scope.from, to: scope.to, interval: interval)
  end

  defp buckets_query(query, bucket) do
    # 每个周期直接对账号去重，同一账号在多个小时或多种互动方式下只计一次。
    source =
      from(h in query,
        select:
          ^%{
            bucket: bucket,
            method: dynamic([r], r.method),
            emotion: dynamic([r], r.emotion),
            participant_key: dynamic([r], r.participant_key)
          }
      )

    total =
      from(h in subquery(source),
        group_by: h.bucket,
        select: %{
          bucket: h.bucket,
          slot: type(^"total", :string),
          name: type(^"", :string),
          count: count(h.participant_key, :distinct)
        }
      )

    methods =
      from(h in subquery(source),
        group_by: [h.bucket, h.method],
        select: %{
          bucket: h.bucket,
          slot: type(^"method", :string),
          name: type(h.method, :string),
          count: count(h.participant_key, :distinct)
        }
      )

    reactions =
      from(h in subquery(source),
        where: h.method == :emotion,
        group_by: [h.bucket, h.emotion],
        select: %{
          bucket: h.bucket,
          slot: type(^"emotion", :string),
          name: h.emotion,
          count: count(h.participant_key, :distinct)
        }
      )

    total |> union_all(^methods) |> union_all(^reactions)
  end

  defp empty_counts, do: %{total: 0, upvote: 0, emotion: 0, comment: 0, emotions: %{}}

  defp summarize(rows) do
    Enum.reduce(rows, empty_counts(), fn
      %{slot: "total", count: n}, acc ->
        %{acc | total: n}

      %{slot: "method", name: method, count: n}, acc ->
        Map.put(acc, String.to_existing_atom(method), n)

      %{slot: "emotion", name: emotion, count: n}, acc ->
        put_in(acc, [:emotions, emotion], n)
    end)
  end

  @doc "将事实过滤及去重下推到查询，再对可见账号分页。"
  def members(%Article{} = article, %User{} = viewer, opts) do
    with {:ok, scope} <- range(article, opts),
         {:ok, scope} <- selection(scope, opts) do
      {historical_count, comment_count} =
        Repo.one(
          from(h in scoped(ArticleParticipationHour, scope),
            select: {count(h.participant_key, :distinct), filter(count(), h.method == :comment)}
          )
        )

      visible = visible_members(article, viewer, scope, comment_count > 0)
      order = %Order{fields: [:listing_ref], directions: [:asc], cursor_fields: [:listing_ref]}

      fingerprint =
        {viewer.id, scope}
        |> :erlang.term_to_binary()
        |> then(&:crypto.hash(:sha256, &1))
        |> Base.url_encode64()

      with {:ok, page} <-
             Pagi.run(visible, opts[:pagi],
               for: ArticleParticipant,
               order: order,
               surface: "article_interaction_members",
               query_fingerprint: fingerprint
             ) do
        total =
          case page do
            %Page.Cursor{} -> Repo.aggregate(visible, :count)
            %Page.Offset{} -> page.total_count
          end

        {:ok,
         %{
           entries: Enum.map(page.entries, &Map.take(&1, [:login, :nickname, :avatar])),
           total_count: total,
           historical_count: historical_count,
           page_info: Page.info(page)
         }}
      end
    end
  end

  defp range(article, %{from: %DateTime{} = start, to: %DateTime{} = finish} = opts) do
    binding_id = opts[:binding_id]
    cutoff = Datetime.shift(DateTime.utc_now(:second), years: -5)

    cond do
      not (whole_hour?(start) and whole_hour?(finish) and DateTime.before?(start, finish)) ->
        {:error, :invalid_insights_range}

      not (is_nil(binding_id) or (is_integer(binding_id) and binding_id > 0)) ->
        {:error, :invalid_article_metric}

      DateTime.before?(start, cutoff) ->
        {:error, :participation_outside_coverage}

      true ->
        # 新文章在创建之前没有互动；老文章在开始收集身份前已有的互动无法还原。
        incomplete =
          Repo.exists?(
            from(s in ArticleParticipationSummary,
              where:
                s.article_id == ^article.id and s.coverage_from > ^article.inserted_at and
                  s.coverage_from > ^start
            )
          )

        if incomplete do
          {:error, :participation_outside_coverage}
        else
          {:ok, %{article_id: article.id, binding_id: binding_id, from: start, to: finish}}
        end
    end
  end

  defp range(_, _), do: {:error, :invalid_insights_range}

  defp whole_hour?(time) do
    time.minute == 0 and time.second == 0 and elem(time.microsecond, 0) == 0 and
      time.utc_offset == 0
  end

  defp selection(scope, opts) do
    method = opts[:method]
    emotion = if is_nil(opts[:emotion]), do: nil, else: to_string(opts[:emotion])

    cond do
      method not in [nil, :upvote, :emotion, :comment] ->
        {:error, :invalid_insights_metric}

      emotion &&
          (method not in [nil, :emotion] or
             emotion not in Enum.map(CMS.list_configured_artiment_emotions(), &to_string/1)) ->
        {:error, :invalid_insights_metric}

      true ->
        {:ok, Map.merge(scope, %{method: method, emotion: emotion})}
    end
  end

  defp scoped(model, scope) do
    query =
      from(row in model,
        where:
          row.article_id == ^scope.article_id and row.hour >= ^scope.from and row.hour < ^scope.to
      )

    query =
      if scope.binding_id, do: where(query, [r], r.binding_id == ^scope.binding_id), else: query

    query = if scope[:method], do: where(query, [r], r.method == ^scope.method), else: query
    if scope[:emotion], do: where(query, [r], r.emotion == ^scope.emotion), else: query
  end

  defp visible_members(article, viewer, scope, with_comments) do
    context =
      if article.thread == :doc do
        Scope.Doc.public()
      else
        Scope.Article.public(article.thread)
      end

    allowed = CMS.gate_scope(Article, viewer, :read, context)

    bindings =
      from(a in allowed,
        where: a.id == ^article.id,
        select: {as(:gate_article_binding).id, as(:gate_article_binding).community_id}
      )
      |> Repo.all()
      |> Enum.filter(fn {id, _} -> is_nil(scope.binding_id) or id == scope.binding_id end)

    binding_ids = Enum.map(bindings, &elem(&1, 0))

    upvotes =
      from(v in ArticleUpvote,
        where:
          v.id == parent_as(:participation_fact).fact_id and
            v.user_id == parent_as(:participant).user_id and v.article_id == ^article.id,
        select: 1
      )

    emotions =
      from(e in ArticleUserEmotion,
        where:
          e.id == parent_as(:participation_fact).fact_id and
            e.user_id == parent_as(:participant).user_id and e.article_id == ^article.id and
            e.emotion == parent_as(:participation_fact).emotion,
        select: 1
      )

    reactions =
      dynamic(
        [f],
        (f.method == :upvote and exists(subquery(upvotes))) or
          (f.method == :emotion and exists(subquery(emotions)))
      )

    query =
      from(f in scoped(ArticleParticipationFact, scope),
        as: :participation_fact,
        join: p in ArticleParticipant,
        as: :participant,
        on: p.id == f.participant_key and p.article_id == f.article_id,
        join: u in User,
        on: u.id == p.user_id,
        where: f.binding_id in ^binding_ids,
        distinct: true,
        select: %{
          listing_ref: p.listing_ref,
          login: u.login,
          nickname: u.nickname,
          avatar: u.avatar
        }
      )

    query =
      if with_comments and bindings != [] do
        context =
          case bindings do
            [{_, community_id}] ->
              Scope.Comment.for_thread(article.thread, community_id: community_id)

            _ ->
              Scope.Comment.all_public()
          end

        # 将授权子查询限制在本篇文章。物化边界避免分页时与外层事实和账号表重新排列连接。
        comments =
          from(c in CMS.gate_scope(Comment, viewer, :list, context),
            where:
              c.article_id == ^article.id and as(:gate_comment_lifecycle).state == :visible and
                as(:gate_comment_binding).id in ^binding_ids,
            select: %{id: c.id, author_id: c.author_id, binding_id: as(:gate_comment_binding).id}
          )

        current =
          from(c in "visible_participation_comments",
            where:
              c.id == parent_as(:participation_fact).fact_id and
                c.author_id == parent_as(:participant).user_id and
                c.binding_id == parent_as(:participation_fact).binding_id,
            select: 1
          )

        association =
          dynamic([f], ^reactions or (f.method == :comment and exists(subquery(current))))

        query
        |> with_cte("visible_participation_comments", as: ^comments, materialized: true)
        |> where(^association)
      else
        where(query, ^reactions)
      end

    from(m in subquery(query))
  end
end
