# 在已迁移的空本地临时库运行。复现与样本见 docs/feature/analysis 下的压测记录。
alias GroupherServer.Repo
config = Repo.config()
database = System.fetch_env!("TEST_DB_NAME")

unless Mix.env() == :test and config[:database] == database and
         Regex.match?(~r/^groupher_hourly_bench_[a-z0-9]+_test$/, database) and
         config[:hostname] in ["localhost", "127.0.0.1"] do
  raise "需要独立本地压测数据库"
end

Application.put_env(
  :groupher_server,
  Repo,
  Keyword.put(config, :pool, DBConnection.ConnectionPool)
)

{:ok, _} = Application.ensure_all_started(:groupher_server)
Logger.configure(level: :warning)

defmodule ArticleParticipationPerf do
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias GroupherServer.{Analysis, CMS, Repo}
  alias Analysis.Model
  alias GroupherServerWeb.Schema

  @tables [
    Model.ArticleParticipant,
    Model.ArticleParticipationHour,
    Model.ArticleParticipationFact,
    Model.ArticleParticipationSummary
  ]
  @counts """
  query($p: ArticlePathInput!, $from: DateTime!, $to: DateTime!) {
    articleParticipation(article:$p, scope:ARTICLE, from:$from, to:$to) { total upvote comment emotion emotions }
  }
  """
  @members """
  query($p: ArticlePathInput!, $from: DateTime!, $to: DateTime!) {
    articleInteractionMembers(article:$p, scope:ARTICLE, from:$from, to:$to, pagi:{cursor:{first:20}}) {
      totalCount historicalCount entries { login }
    }
  }
  """

  def run(user_count, concurrency) do
    false = Repo.exists?(CMS.Model.Article)
    false = Repo.exists?(Model.MetricEvent)
    true = user_count >= 20 and rem(user_count, 4) == 0
    {_, post, _, _} = mock_article(:post)
    users = for i <- 1..user_count, do: {i, elem(db_insert(:user), 1)}
    before = storage()

    {write_us, samples} =
      :timer.tc(fn ->
        users
        |> Task.async_stream(fn {i, user} -> commands(post, i, user) end,
          max_concurrency: concurrency,
          timeout: 120_000,
          ordered: false
        )
        |> Enum.flat_map(fn {:ok, values} -> values end)
      end)

    raw = from(e in Model.MetricEvent, where: e.article_id == ^post.id)
    metrics = Repo.all(from(e in raw, group_by: e.metric, select: {e.metric, count(e.id)}))
    events = Repo.aggregate(raw, :count)
    true = length(samples) == events

    # 第一次写入关系表即记录磁盘页分配，避免事务回滚的死元组膨胀污染体积测量。
    {_, _, first_storage} = replay(raw, events, :full, true)

    trials =
      for variant <- [:baseline, :full, :full, :baseline, :baseline, :full, :full, :baseline] do
        {mode, elapsed, _} = replay(raw, events, variant, false)
        %{mode: mode, ms: elapsed}
      end

    {aggregate_us, ^events} = :timer.tc(fn -> consume(0) end)
    false = Repo.exists?(from(e in raw, where: is_nil(e.aggregated_at)))

    display = %{
      users: user_count,
      concurrency: concurrency,
      writes: length(samples),
      events: Map.new(metrics),
      write_wall_ms: ms(write_us),
      write_latencies: stats(Enum.map(samples, &elem(&1, 1))),
      writes_by_method:
        Map.new(Enum.group_by(samples, &elem(&1, 0), &elem(&1, 1)), fn {method, times} ->
          {method, stats(times)}
        end),
      real_aggregate_ms: ms(aggregate_us),
      paired_aggregation_trials: trials,
      storage_empty: before,
      storage_full: first_storage
    }

    Map.merge(display, reads(user_count))
  end

  def reads(user_count) do
    article = Repo.one!(CMS.Model.Article) |> Repo.preload(author: :user)
    votes = from(v in CMS.Model.ArticleUpvote, where: v.article_id == ^article.id)
    ^user_count = Repo.aggregate(votes, :count)

    ^user_count =
      Repo.one!(
        from(p in CMS.Model.PostReactionInfo,
          where: p.article_id == ^article.id,
          select: p.upvotes_count
        )
      )

    owner = article.author.user
    community = Repo.one!(CMS.Model.Community)
    binding = Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id)

    {started_at, finished_at} =
      Repo.one!(
        from(e in Model.MetricEvent,
          where: e.article_id == ^article.id,
          select: {min(e.occurred_at), max(e.occurred_at)}
        )
      )

    variables = %{
      "p" => %{
        "community" => community.slug,
        "thread" => "POST",
        "innerId" => to_string(binding.inner_id)
      },
      "from" => DateTime.to_iso8601(hour_start(started_at)),
      "to" => DateTime.to_iso8601(DateTime.add(hour_start(finished_at), 1, :hour))
    }

    counts = fn -> query(@counts, "articleParticipation", variables, owner) end
    members = fn -> query(@members, "articleInteractionMembers", variables, owner) end
    expected_comments = div(user_count, 2)

    %{
      "total" => ^user_count,
      "upvote" => ^user_count,
      "emotion" => ^user_count,
      "comment" => ^expected_comments,
      "emotions" => emotions
    } = counts.()

    %{"beer" => ^expected_comments, "heart" => ^expected_comments} = emotions

    %{"entries" => entries, "totalCount" => ^user_count, "historicalCount" => ^user_count} =
      members.()

    true = length(entries) == 20

    query_samples =
      for _ <- 1..60 do
        {counts_us, _} = :timer.tc(counts)
        {members_us, _} = :timer.tc(members)
        %{counts: counts_us, members: members_us}
      end

    %{
      counts_read: stats(Enum.map(query_samples, & &1.counts)),
      members_read: stats(Enum.map(query_samples, & &1.members)),
      verified_counts: counts.(),
      verified_visible: user_count
    }
  end

  # 在同一条已提交的点赞事件上对比只写数值、复用身份键、首次分配身份键三条分支。
  # 外层事务回滚，避免改变人数和待办。计时仅包含指标写入。
  def append_trials do
    event = Repo.one!(from(e in Model.MetricEvent, where: e.metric == :upvote_added, limit: 1))
    {:ok, new_actor} = db_insert(:user)

    attrs =
      Map.take(event, [
        :article_id,
        :article_type,
        :community_id,
        :binding_id,
        :metric,
        :occurred_at,
        :value,
        :total_after,
        :interaction_revision
      ])

    variants = [:numeric, :existing, :first]

    samples =
      for i <- 0..59, offset <- 0..2 do
        variant = Enum.at(variants, rem(i + offset, 3))

        payload =
          case variant do
            :numeric -> attrs
            :existing -> Map.merge(attrs, %{user_id: event.user_id, fact_id: event.fact_id})
            :first -> Map.merge(attrs, %{user_id: new_actor.id, fact_id: event.fact_id})
          end
          |> Map.put(:operation_id, Ecto.UUID.generate())

        {:error, elapsed} =
          Repo.transaction(fn ->
            {elapsed, {:ok, :pass}} = :timer.tc(fn -> Analysis.MetricEvent.append(payload) end)
            Repo.rollback(elapsed)
          end)

        {variant, elapsed}
      end

    samples
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {mode, times} -> {mode, stats(times)} end)
  end

  defp commands(post, i, user) do
    emotion = if rem(i, 2) == 0, do: :heart, else: :beer

    actions = [
      {:upvote, fn -> CMS.Interactions.upvote(post, user, Ecto.UUID.generate()) end},
      {:emotion, fn -> CMS.Interactions.emotion(post, emotion, user, Ecto.UUID.generate()) end}
    ]

    extra =
      case rem(i, 4) do
        0 ->
          [
            {:undo_upvote,
             fn -> CMS.Interactions.undo_upvote(post, user, Ecto.UUID.generate()) end},
            {:re_upvote, fn -> CMS.Interactions.upvote(post, user, Ecto.UUID.generate()) end}
          ]

        _ ->
          []
      end

    comments =
      if rem(i, 2) == 0 do
        [
          {:comment,
           fn ->
             CMS.Comments.create_comment(:post, post, mock_comment(), user, Ecto.UUID.generate())
           end}
        ]
      else
        []
      end

    for {name, action} <- actions ++ extra ++ comments do
      {time, {:ok, _}} = :timer.tc(action)
      {name, time}
    end
  end

  defp replay(raw, events, mode, capture?) do
    {:error, {elapsed, tables}} =
      Repo.transaction(fn ->
        if mode == :baseline do
          # 在计时前隐藏身份维度。其余事件、小时次数、表情末值和确认路径完全相同。
          {^events, _} = Repo.update_all(raw, set: [participant_key: nil])
        end

        {elapsed, ^events} = :timer.tc(fn -> consume(0) end)
        Repo.rollback({elapsed, if(capture?, do: storage())})
      end)

    {mode, ms(elapsed), tables}
  end

  defp consume(acc) do
    case Analysis.Aggregator.run(128) do
      {:ok, 0} -> acc
      {:ok, count} -> consume(acc + count)
    end
  end

  defp query(document, name, variables, owner) do
    {:ok, %{data: %{^name => result}} = response} =
      Absinthe.run(document, Schema, variables: variables, context: %{cur_user: owner})

    false = Map.has_key?(response, :errors)
    result
  end

  defp storage do
    Map.new(@tables, fn model ->
      table = model.__schema__(:source)

      {heap, indexes} =
        Repo.one!(
          from(c in "pg_class",
            prefix: "pg_catalog",
            join: n in "pg_namespace",
            on: n.oid == c.relnamespace,
            where: c.relname == ^table and n.nspname == "cms",
            select:
              {fragment("pg_relation_size(?)", c.oid), fragment("pg_indexes_size(?)", c.oid)}
          )
        )

      {table, %{rows: Repo.aggregate(model, :count), heap_bytes: heap, index_bytes: indexes}}
    end)
  end

  defp hour_start(time), do: DateTime.from_unix!(div(DateTime.to_unix(time), 3600) * 3600)
  defp ms(time), do: Float.round(time / 1000, 2)

  defp stats(samples) do
    sorted = Enum.sort(samples)

    %{
      n: length(sorted),
      p50_ms: ms(Enum.at(sorted, ceil(length(sorted) * 0.5) - 1)),
      p95_ms: ms(Enum.at(sorted, ceil(length(sorted) * 0.95) - 1))
    }
  end
end

user_count = String.to_integer(System.get_env("PERF_USERS", "160"))

result =
  case System.get_env("PERF_MODE", "full") do
    "reads" ->
      ArticleParticipationPerf.reads(user_count)

    "append" ->
      ArticleParticipationPerf.append_trials()

    "full" ->
      ArticleParticipationPerf.run(
        user_count,
        String.to_integer(System.get_env("PERF_CONCURRENCY", "8"))
      )
  end

IO.puts(Jason.encode!(result, pretty: true))
