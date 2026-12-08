# MIX_ENV=test TEST_DB_NAME=<local_test> COMMENT_BENCH_OUTPUT=<report.json> \
#   mix run --no-start scripts/ticket_comment_interaction_perf.exs
# COMMENT_BENCH_REUSE=<同库旧报告.json> 可在原有两组来源和卡片上复测。
# COMMENT_BENCH_PROBE_ONLY=1 配合 REUSE，仅验证空队列时命令提交到卡片可见的延迟。
# 在独立测试库运行。变更 COMMENT_BENCH 的夹具规模会写入报告。
alias GroupherServer.Repo
name = System.fetch_env!("TEST_DB_NAME")
output = System.fetch_env!("COMMENT_BENCH_OUTPUT")
config = Repo.config()

unless Mix.env() == :test and String.ends_with?(name, "_test") and config[:database] == name and
         config[:hostname] in ["localhost", "127.0.0.1"] do
  raise("请选择本地隔离测试库")
end

Application.put_env(
  :groupher_server,
  Repo,
  Keyword.merge(config,
    log: false,
    migration_source: "ticket_comment_perf_migrations",
    pool_size: String.to_integer(System.get_env("COMMENT_BENCH_POOL", "27")),
    pool: DBConnection.ConnectionPool
  )
)

{:ok, _} = Application.ensure_all_started(:groupher_server)
Logger.configure(level: :warning)
:ok = :code.ensure_modules_loaded(Application.spec(:groupher_server, :modules))

defmodule TicketCommentPerf.JobSchema do
  use Ecto.Migration
  @version System.system_time(:microsecond)
  def version, do: @version
  def schema_name, do: "ticket_comment_perf_#{@version}"
  def up, do: Oban.Migration.up(prefix: schema_name(), create_schema: true)
end

defmodule TicketCommentPerf do
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Gate.RateLimit.Publish
  alias CMS.Model.{CommentUpvote, CommentReactionInfo}
  alias CMS.Model.Interaction.RoaringBitmap
  alias CMS.Tickets
  alias Tickets.{InteractionIntents, FeedbackProjection}
  alias Tickets.Model.{InteractionIntent, FeedbackSummary, Source}
  require RoaringBitmap

  def run(label, stride, cfg, previous) do
    Application.put_env(:groupher_server, :env, :test)
    {c, comment, owner, tickets, ids, bootstrap_ms} = fixture(label, stride, cfg, previous)
    bitmap = verify!(c, tickets, comment, ids)
    [first_id | _] = ids
    actor = Repo.get!(User, first_id)
    command = uuid()
    for _ <- 1..2, do: ok!(CMS.Interactions.undo_upvote(comment, actor, command))
    drain(c.id)
    verify!(c, tickets, comment, tl(ids))
    command = uuid()
    for _ <- 1..2, do: ok!(CMS.Interactions.upvote(comment, actor, command))
    drain(c.id)
    verify!(c, tickets, comment, ids)
    Application.put_env(:groupher_server, :env, :dev)
    actors = Repo.all(from(u in User, where: u.id in ^Enum.take(ids, 20), order_by: u.id))

    telemetry =
      :ets.new(:comment_perf_queries, [:duplicate_bag, :public, write_concurrency: true])

    observer = "comment-perf-#{c.id}"

    :ok =
      :telemetry.attach_many(
        observer,
        [[:groupher_server, :repo, :query], [:oban, :job, :stop]],
        &__MODULE__.observe/4,
        telemetry
      )

    hot = load!(c, comment, actors, cfg.seconds)
    # 每个应用账号先撤赞，下一秒加回。检查最终名单的每个身份。
    expected = if rem(cfg.seconds, 2) == 1, do: Enum.drop(ids, length(actors)), else: ids
    final = verify!(c, tickets, comment, expected)
    reads = reads!(c, tickets, owner, cfg.samples, length(expected))

    :ok = :telemetry.detach(observer)

    timings =
      telemetry
      |> :ets.tab2list()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {k, times} ->
        {k, Map.put(stats(times), :total_ms, Enum.sum(times))}
      end)

    :ets.delete(telemetry)

    %{
      telemetry: timings,
      distribution: label,
      stride: stride,
      community_id: c.id,
      doc_id: comment.article_id,
      comment_id: comment.id,
      ticket_ids: Enum.map(tickets, & &1.id),
      users: cfg.users,
      bootstrap_ms: bootstrap_ms,
      initial: bitmap,
      final: final,
      reads: reads,
      writes: hot
    }
  end

  def probe!(label, stride, cfg, prior) when is_map(prior) do
    {c, comment, _owner, tickets, ids, nil} = fixture(label, stride, cfg, prior)
    pending = from(ch in InteractionIntent, where: ch.community_id == ^c.id)
    false = Repo.exists?(pending)
    actor = Repo.get!(User, hd(ids))
    Application.put_env(:groupher_server, :env, :dev)
    Oban.resume_queue(queue: :ticket_feedback)

    steps =
      for {method, expected} <- [{:undo_upvote, tl(ids)}, {:upvote, ids}], into: %{} do
        false = Repo.exists?(pending)

        {command_ms, {:ok, _}} =
          elapsed(fn -> apply(CMS.Interactions, method, [comment, actor, uuid()]) end)

        start = System.monotonic_time(:microsecond)
        {reads, ms} = until_ready!(c, Enum.map(tickets, & &1.id), length(expected), start, 1)
        verify!(c, tickets, comment, expected)

        {method,
         %{
           command_ms: command_ms,
           commit_return_to_all_cards_ready_ms: ms,
           card_batch_reads: reads,
           verified_users_per_card: length(expected)
         }}
      end

    Oban.pause_queue(queue: :ticket_feedback)

    %{
      distribution: label,
      community_id: c.id,
      comment_id: comment.id,
      cards: length(tickets),
      steps: steps
    }
  end

  defp until_ready!(c, tickets, total, start, reads) do
    result = ok!(Tickets.feedback_summaries(c, tickets))
    elapsed = (System.monotonic_time(:microsecond) - start) / 1000

    ready? =
      Enum.all?(tickets, fn ticket ->
        match?(%{state: :ready, participants_count: ^total}, result[ticket].participation)
      end)

    cond do
      ready? ->
        {reads, elapsed}

      elapsed > 30_000 ->
        raise("互动命令提交超过 30 秒，卡片仍未到达 #{total} 人")

      true ->
        Process.sleep(25)
        until_ready!(c, tickets, total, start, reads + 1)
    end
  end

  defp fixture(label, stride, cfg, nil) do
    {:ok, owner} = db_insert(:user)
    unique = "comment-perf-" <> Base.encode16(:crypto.strong_rand_bytes(5), case: :lower)
    {:ok, c} = mock_community(owner, %{slug: unique, title: unique})
    {_, doc, _, _} = mock_article(:doc, c, owner)
    {_, seed_post, _, _} = mock_article(:post, c, owner)
    {:ok, comment} = CMS.Comments.create_comment(:doc, doc, mock_comment("热门评论"), owner, uuid())

    {:ok, _} =
      GroupherServer.Test.PassportFixture.grant_community(
        owner,
        c.slug,
        Map.new(
          ~w(ticket.create ticket.read_internal ticket.manage_visibility ticket.link_source),
          &{&1, true}
        )
      )

    ids = seed!(comment, c, stride, cfg.users)
    tickets = for n <- 1..cfg.cards, do: card(c, owner, seed_post, comment, n)
    IO.puts("#{label} 已准备 #{length(ids)} 个有效点赞和 #{length(tickets)} 张卡片")
    {bootstrap_ms, _} = elapsed(fn -> drain(c.id) end)
    {c, comment, owner, tickets, ids, bootstrap_ms}
  end

  defp fixture(_label, stride, cfg, prior) do
    %{"stride" => ^stride, "community_id" => cid, "ticket_ids" => keys, "comment_id" => id} =
      prior

    c = Repo.get!(CMS.Model.Community, cid)
    cm = Repo.get!(CMS.Model.Comment, id)
    owner = Repo.get!(User, cm.author_id)

    tickets =
      Repo.all(
        from(b in CMS.Model.ArticleBinding,
          where: b.community_id == ^cid and b.article_id in ^keys,
          order_by: b.inner_id,
          select: %{id: b.article_id, number: b.inner_id}
        )
      )

    ids =
      Repo.all(
        from(v in CommentUpvote,
          where: v.comment_id == ^id,
          order_by: v.user_id,
          select: v.user_id
        )
      )

    true = length(ids) == cfg.users and length(tickets) == cfg.cards
    true = List.last(ids) - hd(ids) == (length(ids) - 1) * stride
    {c, cm, owner, tickets, ids, nil}
  end

  # 仅采本运行的互动写进程、名单读取及 Ticket worker 事务。SQL 文本和业务参数不进入报告。
  def observe([:oban, :job, :stop], %{duration: ns}, %{job: %{queue: "ticket_feedback"}}, table) do
    :ets.insert(table, {"worker.job", milliseconds(ns)})
  end

  def observe([:groupher_server, :repo, :query], times, %{query: query}, table)
      when is_binary(query) do
    area = Process.get(:comment_perf_area)

    cond do
      String.starts_with?(
        query,
        "SELECT pg_advisory_xact_lock(hashtextextended('cms.ticket_feedback:"
      ) ->
        Process.put(:comment_perf_worker, true)
        :ets.insert(table, {"worker.lock", milliseconds(times.query_time)})

      Process.get(:comment_perf_worker) ->
        :ets.insert(table, {"worker." <> sql_class(query), milliseconds(times.query_time)})
        if query in ["commit", "rollback"], do: Process.delete(:comment_perf_worker)

      area ->
        {bucket, duration} =
          case area do
            :write -> {"write.db", times.query_time}
            :roster -> {"roster." <> sql_class(query), times.query_time}
          end

        :ets.insert(table, {bucket, milliseconds(duration)})

        if area == :write and times[:queue_time] do
          :ets.insert(table, {"write.checkout", milliseconds(times.queue_time)})
        end

      true ->
        :ok
    end
  end

  def observe(_, _, _, _), do: :ok
  defp milliseconds(time), do: System.convert_time_unit(time, :native, :microsecond) / 1000

  defp sql_class(sql) do
    cond do
      String.starts_with?(sql, "SELECT count(") -> "count"
      String.contains?(sql, "rb64_build(") -> "bitmap"
      String.contains?(sql, "ticket_feedback_members") -> "users"
      String.contains?(sql, "ticket_feedback_summaries") -> "summaries"
      String.contains?(sql, "ticket_interaction_intents") -> "changes"
      true -> "other"
    end
  end

  defp seed!(comment, c, stride, size) do
    base = (Repo.aggregate(User, :max, :id) || 0) + 1024
    now = DateTime.utc_now(:second)
    ids = Enum.map(0..(size - 1), &(base + &1 * stride))

    {:ok, _} =
      Repo.transact(fn ->
        for chunk <- Enum.chunk_every(ids, 500) do
          rows =
            for id <- chunk do
              login = "cperf#{c.id}u#{id}"

              %{
                id: id,
                login: login,
                nickname: login,
                avatar: "/bench.png",
                inserted_at: now,
                updated_at: now
              }
            end

          Repo.insert_all(User, rows)

          facts =
            for id <- chunk,
                id != hd(ids),
                do: %{user_id: id, comment_id: comment.id, inserted_at: now, updated_at: now}

          Repo.insert_all(CommentUpvote, facts)
        end

        ok!(CMS.Interactions.upvote(comment, Repo.get!(User, hd(ids)), uuid()))

        {1, _} =
          Repo.update_all(
            from(r in CommentReactionInfo,
              where: r.comment_id == ^comment.id,
              update: [
                set: [
                  upvotes_count: ^size,
                  upvoted_user_ids: RoaringBitmap.merge(r.upvoted_user_ids, ^ids)
                ]
              ]
            ),
            []
          )

        {:ok, size}
      end)

    ids
  end

  defp card(c, owner, seed_post, comment, n) do
    if Repo.exists?(from(t in Publish.Model.PublishThrottle, where: t.user_id == ^owner.id)) do
      ok!(
        Publish.mock_publish_throttle_attr(:last_publish_time, owner,
          minutes: -Publish.Config.publish_throttle().interval_minutes
        )
      )
    end

    draft =
      ok!(
        Tickets.create_from_post(
          c,
          seed_post.id,
          %{title: "评论容量 #{n}", digest: "评论来源"},
          owner,
          uuid()
        )
      )

    state = fn -> ok!(Tickets.internal_ticket(c, draft.id, owner)) end

    ok!(
      Tickets.link_source(
        c,
        draft.id,
        :comment,
        comment.id,
        state.().workflow_version,
        owner,
        uuid()
      )
    )

    link = Repo.get_by!(Source, ticket_id: draft.id, post_id: seed_post.id)
    ok!(Tickets.unlink_source(c, draft.id, link.id, state.().workflow_version, owner, uuid()))
    t = state.()

    ok!(
      Tickets.publish(
        c,
        t.id,
        "容量验收",
        t.working_copy_revision,
        t.lifecycle_version,
        t.workflow_version,
        owner,
        uuid(),
        Tickets.Publication.preview_anchor(c, t.id)
      )
    )

    binding = Repo.get_by!(CMS.Model.ArticleBinding, community_id: c.id, article_id: t.id)
    %{id: t.id, number: binding.inner_id}
  end

  defp verify!(c, tickets, comment, expected) do
    scopes = Enum.map(tickets, &FeedbackProjection.ticket(&1.id))
    expected = Enum.sort(expected)

    ^expected =
      Repo.all(
        from(v in CommentUpvote,
          where: v.comment_id == ^comment.id,
          order_by: v.user_id,
          select: v.user_id
        )
      )

    first_six =
      expected
      |> Enum.sort_by(fn id -> ok!(CMS.Snapshot.MemberRef.encode(%{id: id})) end)
      |> Enum.take(6)

    rows =
      Repo.all(
        from(s in FeedbackSummary,
          where: s.community_id == ^c.id and s.scope in ^scopes,
          select:
            {s.participants_count, fragment("rb64_to_array(?)", s.interaction_user_ids),
             fragment("pg_column_size(?)", s.interaction_user_ids), s.preview_users}
        )
      )

    true = length(rows) == length(scopes)

    sizes =
      for {count, members, bytes, preview} <- rows do
        unless count == length(expected) and members == expected and
                 Enum.map(preview, & &1.id) == first_six do
          raise("卡片位图、人数或预览不匹配: #{count}/#{length(members)}/#{length(expected)}")
        end

        bytes
      end

    %{
      card_count: length(rows),
      exact_users_per_card: length(expected),
      bitmap_min_bytes: Enum.min(sizes),
      bitmap_max_bytes: Enum.max(sizes),
      bitmap_total_bytes: Enum.sum(sizes)
    }
  end

  defp reads!(c, tickets, owner, samples, expected) do
    ids = Enum.map(tickets, & &1.id)
    args = %{ticket_number: hd(tickets).number}
    source = ok!(Tickets.feedback_page(:sources, c, args, owner))
    [%{source_type: :comment, source_ref: ref}] = source.entries
    detail = Map.put(args, :source, %{source_type: :comment, source_ref: ref})

    %{state: :ready, total_count: ^expected} =
      ok!(Tickets.feedback_page(:participants, c, detail, owner))

    queries = [
      cards: fn -> ok!(Tickets.feedback_summaries(c, ids)) end,
      source_directory: fn -> ok!(Tickets.feedback_page(:sources, c, args, owner)) end,
      participants_first_page: fn ->
        ok!(Tickets.feedback_page(:participants, c, detail, owner))
      end
    ]

    Map.new(queries, fn {name, query} ->
      query.()
      if name == :participants_first_page, do: Process.put(:comment_perf_area, :roster)
      result = {name, stats(for _ <- 1..samples, do: elem(elapsed(query), 0))}
      Process.delete(:comment_perf_area)
      result
    end)
  end

  defp load!(_, _, _, 0), do: %{submitted: 0}

  defp load!(c, comment, actors, seconds) do
    Oban.resume_queue(queue: :ticket_feedback)
    start = System.monotonic_time(:millisecond) + 200
    parent = self()
    monitor = Task.async(fn -> monitor(c.id, parent, 0) end)

    writes =
      actors
      |> Enum.with_index()
      |> Task.async_stream(
        fn {actor, n} ->
          Process.put(:comment_perf_area, :write)

          for second <- 0..(seconds - 1) do
            at = start + second * 1000 + div(n * 1000, length(actors))
            Process.sleep(max(0, at - System.monotonic_time(:millisecond)))

            dispatch = System.monotonic_time(:millisecond)

            {ms, result} =
              elapsed(fn ->
                if rem(second, 2) == 0 do
                  CMS.Interactions.undo_upvote(comment, actor, uuid())
                else
                  CMS.Interactions.upvote(comment, actor, uuid())
                end
              end)

            %{
              ms: ms,
              dispatch_ms: dispatch - at,
              arrived_ms: dispatch - at + ms,
              inside_window: dispatch - start + ms <= seconds * 1000,
              ok: match?({:ok, _}, result),
              error: if(match?({:error, _}, result), do: inspect(result))
            }
          end
        end,
        max_concurrency: length(actors),
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, requests} -> requests end)

    wait_empty!(c.id, System.monotonic_time(:millisecond) + 120_000)
    send(monitor.pid, :complete)
    oldest = Task.await(monitor)
    Oban.pause_queue(queue: :ticket_feedback)
    failed = Enum.reject(writes, & &1.ok)
    if failed != [], do: raise("未成功的写请求 #{inspect(Enum.take(failed, 3))}")

    %{
      submitted: length(writes),
      accepted: length(writes),
      request_ms: stats(Enum.map(writes, & &1.ms)),
      arrival_to_result: stats(Enum.map(writes, & &1.arrived_ms)),
      dispatch_delay: stats(Enum.map(writes, & &1.dispatch_ms)),
      completed_in_window: Enum.count(writes, & &1.inside_window),
      max_observed_oldest_intent_ms: oldest,
      finished_and_drained_ms: System.monotonic_time(:millisecond) - start
    }
  end

  defp monitor(id, parent, peak) do
    age =
      Repo.one(
        from(ch in InteractionIntent,
          where: ch.community_id == ^id,
          select:
            fragment(
              "extract(epoch from clock_timestamp() - min(?))::float8 * 1000",
              ch.inserted_at
            )
        )
      ) || 0

    peak = max(peak, age)

    receive do
      :complete -> peak
    after
      75 -> if Process.alive?(parent), do: monitor(id, parent, peak), else: peak
    end
  end

  defp wait_empty!(id, deadline) do
    if Repo.exists?(from(ch in InteractionIntent, where: ch.community_id == ^id)) do
      if System.monotonic_time(:millisecond) > deadline, do: raise("等待互动队列排空超时")
      Process.sleep(50)
      wait_empty!(id, deadline)
    end
  end

  defp drain(id) do
    case Repo.one(
           from(ch in InteractionIntent,
             where: ch.community_id == ^id,
             order_by: ch.id,
             limit: 1,
             select: ch.id
           )
         ) do
      nil ->
        :ok

      next ->
        ok!(InteractionIntents.consume(id, next))
        drain(id)
    end
  end

  defp ok!({:ok, value}), do: value
  defp ok!(result), do: raise("容量夹具业务调用失败 #{inspect(result)}")

  defp elapsed(f) do
    {us, value} = :timer.tc(f)
    {us / 1000, value}
  end

  defp stats(times) do
    sorted = Enum.sort(times)

    %{
      samples: length(times),
      p50_ms: Enum.at(sorted, ceil(length(sorted) * 0.5) - 1),
      p95_ms: Enum.at(sorted, ceil(length(sorted) * 0.95) - 1),
      max_ms: List.last(sorted)
    }
  end

  defp uuid, do: Ecto.UUID.generate()
end

job = TicketCommentPerf.JobSchema
:ok = Ecto.Migrator.up(Repo, job.version(), job, log: false)

{:ok, _} =
  Oban.start_link(
    repo: Repo,
    prefix: job.schema_name(),
    queues: [ticket_feedback: [limit: 3, paused: true], member_preview: 3],
    plugins: [],
    notifier: Oban.Notifiers.Isolated,
    stage_interval: 250
  )

int = fn key, fallback ->
  System.get_env("COMMENT_BENCH_" <> key, fallback) |> String.to_integer()
end

cfg = %{
  users: int.("USERS", "10000"),
  cards: int.("CARDS", "20"),
  samples: int.("SAMPLES", "30"),
  seconds: int.("SECONDS", "60")
}

fixtures = [{"dense", 1}, {"sparse", 65_537}]

prior =
  case System.get_env("COMMENT_BENCH_REUSE") do
    nil ->
      %{}

    path ->
      %{"database" => ^name, "runs" => runs} = path |> File.read!() |> Jason.decode!()
      Map.new(runs, &{&1["distribution"], &1})
  end

results =
  Enum.map(fixtures, fn {label, stride} ->
    IO.puts("正在准备 #{label} 评论负载")

    result =
      if System.get_env("COMMENT_BENCH_PROBE_ONLY") == "1" do
        TicketCommentPerf.probe!(label, stride, cfg, Map.fetch!(prior, label))
      else
        TicketCommentPerf.run(label, stride, cfg, prior[label])
      end

    IO.inspect(result, label: label, limit: 8)
    result
  end)

File.mkdir_p!(Path.dirname(output))

File.write!(
  output,
  Jason.encode!(%{database: name, parameters: cfg, runs: results}, pretty: true)
)
