defmodule GroupherServer.Test.Performance.InteractionA8.RuntimeLoadTest do
  @moduledoc "正式互动运行链路的有界共同负载，使用当前 worktree 独立 dev 数据库。"
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    Publication,
    ReactionStats
  }

  alias CMS.Model.{Article, ArticleBinding, ArticleUpvote, Community}
  alias GroupherServer.Accounts.Model.User
  alias CMS.Outbox.InteractionDispatcher

  @endpoint GroupherServerWeb.Endpoint
  @moduletag :performance
  @moduletag timeout: 1_200_000
  @moduletag skip: System.get_env("INTERACTION_A8") != "1"
  @foreground GroupherServer.InteractionA8Repo

  @private """
  query State($paths: [ArticlePathInput!]!) {
    articleInteractionStates(paths: $paths) {
      interactionRevision viewerHasUpvoted publishedUpvotesCount publishedViewerHasUpvoted
    }
  }
  """

  test "真实 GraphQL 共同负载、后台调度、停止写入后自动追平" do
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
    root = Path.expand("../../../../..", __DIR__)
    target = verified_dev_target(root)
    assert target[:database] != Repo.config()[:database]
    assert String.ends_with?(target[:database], "_dev")
    previous_target = Application.fetch_env!(:groupher_server, :managed_database_target)
    previous_repo = Application.fetch_env!(:groupher_server, Repo)
    Application.put_env(:groupher_server, :managed_database_target, target)
    Application.put_env(:groupher_server, Repo, Keyword.merge(previous_repo, target))

    on_exit(fn ->
      Application.put_env(:groupher_server, Repo, previous_repo)
      Application.put_env(:groupher_server, :managed_database_target, previous_target)
    end)

    start_repo(@foreground, target, 12)
    start_repo(GroupherServer.InteractionRepo, target, 2)
    Repo.put_dynamic_repo(@foreground)
    fixture_count = Repo.aggregate(Article, :count)
    assert fixture_count in [0, 64]
    previous_sources = Repo.aggregate(InteractionEvent, :count)
    resume? = System.get_env("INTERACTION_A8_RESUME") == "1"

    if resume?,
      do: assert(fixture_count == 64 and previous_sources > 0),
      else: assert(previous_sources == 0 and Repo.aggregate(ConsumerTodo, :count) == 0)

    {community, targets, actors} = fixtures(fixture_count)
    first = hd(targets)

    paths =
      Map.new(targets, fn article ->
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        {article.id,
         %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}}
      end)

    start_supervised!(
      {Oban,
       repo: Repo,
       get_dynamic_repo: fn -> GroupherServer.InteractionRepo end,
       queues: [
         interaction_dispatch: 1,
         interaction_stats: 2,
         interaction_preview: 1,
         interaction_effects: 2
       ],
       plugins: [],
       testing: :disabled,
       log: false}
    )

    start_supervised!(InteractionDispatcher)
    recovery_started = System.monotonic_time(:millisecond)
    initial_pending = pending_count()
    recovery_complete = await_drain(recovery_started + 30_000)
    recovery_ms = System.monotonic_time(:millisecond) - recovery_started
    assert recovery_complete

    seconds = String.to_integer(System.get_env("INTERACTION_A8_SECONDS", "30"))
    pairs = String.to_integer(System.get_env("INTERACTION_A8_PAIRS", "3"))

    concurrency =
      System.get_env("INTERACTION_A8_CONCURRENCY", "4,12,24")
      |> String.split(",")
      |> Enum.map(&String.to_integer/1)

    output = System.fetch_env!("INTERACTION_A8_REPORT")

    report = %{
      database: target[:database],
      foreground_pool: 12,
      background_pool: 2,
      duration_seconds: seconds,
      pairs: pairs,
      prior_source_count: previous_sources,
      prior_pending: initial_pending,
      recovery_ms: recovery_ms,
      windows: []
    }

    File.write!(output, Jason.encode!(report, pretty: true))

    report =
      Enum.reduce_while(
        for(
          lanes <- concurrency,
          pair <- 1..pairs,
          mode <- [:hotspot, :distributed],
          do: {lanes, pair, mode}
        ),
        report,
        fn {lanes, pair, mode}, report ->
          selected = if mode == :hotspot, do: [first], else: targets
          result = window(selected, paths, Enum.take(actors, lanes), seconds)
          result = Map.merge(result, %{lanes: lanes, pair: pair, mode: mode})
          report = Map.update!(report, :windows, &(&1 ++ [result]))
          File.write!(output, Jason.encode!(report, pretty: true))
          IO.puts("A8 window #{lanes}/#{pair}/#{mode}: #{inspect(result, limit: 30)}")

          if result.drain_complete and result.errors == 0 and result.mismatches == 0,
            do: {:cont, report},
            else: {:halt, report}
        end
      )

    File.write!(output, Jason.encode!(report, pretty: true))

    assert length(report.windows) == length(concurrency) * pairs * 2

    assert Enum.all?(
             report.windows,
             &(&1.errors == 0 and &1.drain_complete and &1.mismatches == 0)
           )
  after
    Repo.put_dynamic_repo(Repo)
  end

  defp fixtures(0) do
    {community, first, _, owner} = mock_article(:post)
    targets = [first | for(_ <- 1..63, do: elem(mock_article(:post, community, owner), 1))]
    actors = for _ <- 1..24, do: elem(db_insert(:user), 1)
    {community, targets, actors}
  end

  defp fixtures(64) do
    # A failed startup before any interaction leaves exactly the same fresh fixtures.
    targets =
      Repo.all(from(a in Article, where: a.thread == :post, order_by: [a.inserted_at, a.id]))

    assert length(targets) == 64
    binding = Repo.get_by!(ArticleBinding, article_id: hd(targets).id)
    community = Repo.get!(Community, binding.community_id)

    owner_id =
      Repo.one!(
        from(a in Article,
          join: author in assoc(a, :author),
          where: a.id == ^hd(targets).id,
          select: author.user_id
        )
      )

    actors = Repo.all(from(u in User, where: u.id != ^owner_id, order_by: u.id))
    assert length(actors) == 24
    {community, targets, actors}
  end

  defp verified_dev_target(root) do
    # test_helper installs a fake public asset URL after Mix validates the checkout.
    # Restore the pre-fixture absence for the independent database ownership check.
    endpoint = System.get_env("ASSETS_PUBLIC_ENDPOINT")
    assert endpoint == "https://assets.test"
    System.delete_env("ASSETS_PUBLIC_ENDPOINT")

    try do
      GroupherLinkedCheckoutGuard.resolve!(root, :dev)
    after
      System.put_env("ASSETS_PUBLIC_ENDPOINT", endpoint)
    end
  end

  defp start_repo(name, target, pool_size) do
    start_supervised!(
      Supervisor.child_spec(
        {Repo,
         Keyword.merge(target,
           name: name,
           pool: DBConnection.ConnectionPool,
           pool_size: pool_size,
           telemetry_prefix: [:groupher_server, :interaction_a8]
         )},
        id: name
      )
    )
  end

  defp window(targets, paths, actors, seconds) do
    ids = Enum.map(targets, & &1.id)
    # Every lane reads its current relation before alternating each independent target.
    existing =
      Repo.all(
        from(f in ArticleUpvote, where: f.article_id in ^ids, select: {f.article_id, f.user_id})
      )
      |> MapSet.new()

    deadline = System.monotonic_time(:millisecond) + seconds * 1_000

    reader =
      Task.async(fn ->
        Repo.put_dynamic_repo(@foreground)
        probe_until(deadline, ids, paths, hd(actors), [])
      end)

    started = System.monotonic_time(:millisecond)

    tasks =
      for {actor, lane} <- Enum.with_index(actors) do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)
          states = Map.new(ids, &{&1, MapSet.member?(existing, {&1, actor.id})})
          operations(deadline, ids, paths, actor, states, lane, [])
        end)
      end

    rows = tasks |> Enum.flat_map(&Task.await(&1, 90_000 + seconds * 1_000))
    probes = Task.await(reader, 90_000 + seconds * 1_000)
    elapsed = System.monotonic_time(:millisecond) - started
    drain_started = System.monotonic_time(:millisecond)
    drained = await_drain(drain_started + 30_000)
    drain_ms = System.monotonic_time(:millisecond) - drain_started

    actual =
      Repo.all(
        from(f in ArticleUpvote,
          where: f.article_id in ^ids,
          group_by: f.article_id,
          select: {f.article_id, count(f.id)}
        )
      )
      |> Map.new()

    published =
      Repo.all(
        from(s in ReactionStats,
          where: s.article_id in ^ids and s.type == "upvote",
          select: {s.article_id, s.count}
        )
      )
      |> Map.new()

    mismatches = Enum.count(ids, &(Map.get(actual, &1, 0) != Map.get(published, &1, 0)))
    successful = Enum.filter(rows, & &1.ok)

    %{
      attempts: length(rows),
      confirmed: length(successful),
      errors: length(rows) - length(successful),
      elapsed_ms: elapsed,
      throughput: length(successful) * 1_000 / max(elapsed, 1),
      request_latency_us: percentiles(Enum.map(rows, & &1.latency)),
      reader_latency_us: percentiles(Enum.map(probes, & &1.latency)),
      reader_errors: Enum.count(probes, &(not &1.ok)),
      drain_ms: drain_ms,
      drain_complete: drained,
      mismatches: mismatches,
      pending_max: Enum.max(Enum.map(probes, & &1.pending), fn -> 0 end),
      pending_samples: Enum.map(probes, &Map.take(&1, [:at, :pending, :roles])),
      source_count: Repo.aggregate(InteractionEvent, :count),
      publication_count: Repo.aggregate(Publication, :count),
      error_examples: rows |> Enum.reject(& &1.ok) |> Enum.take(3)
    }
  end

  defp operations(deadline, ids, paths, actor, states, index, rows) do
    if System.monotonic_time(:millisecond) >= deadline do
      rows
    else
      id = Enum.at(ids, rem(index, length(ids)))
      current = Map.fetch!(states, id)
      field = if current, do: "undoUpvotePost", else: "upvotePost"

      query =
        "mutation Vote($article: ArticlePathInput!, $commandId: ID!) { #{field}(article: $article, commandId: $commandId) { reactionOutcome articleStats { upvotesCount interactionRevision } interactionState { viewerHasUpvoted publishedUpvotesCount publishedViewerHasUpvoted } } }"

      start = System.monotonic_time(:microsecond)

      result =
        post(simu_conn(:user, actor), "/graphql", %{
          query: query,
          variables: %{article: paths[id], commandId: Ecto.UUID.generate()}
        })
        |> json_response(200)

      latency = System.monotonic_time(:microsecond) - start
      ok = get_in(result, ["data", field, "reactionOutcome"]) == "CHANGED"
      states = if ok, do: Map.put(states, id, not current), else: states
      row = %{ok: ok, latency: latency, error: if(ok, do: nil, else: Map.get(result, "errors"))}
      operations(deadline, ids, paths, actor, states, index + 1, [row | rows])
    end
  end

  defp probe_until(deadline, ids, paths, actor, rows) do
    if System.monotonic_time(:millisecond) >= deadline do
      rows
    else
      start = System.monotonic_time(:microsecond)

      result =
        post(simu_conn(:user, actor), "/graphql", %{
          query: @private,
          variables: %{paths: Enum.map(Enum.take(ids, 5), &paths[&1])}
        })
        |> json_response(200)

      latency = System.monotonic_time(:microsecond) - start
      roles = pending_roles()
      pending = Enum.sum(Map.values(roles))
      Process.sleep(250)

      probe_until(deadline, ids, paths, actor, [
        %{
          at: System.system_time(:millisecond),
          pending: pending,
          roles: roles,
          latency: latency,
          ok: not Map.has_key?(result, "errors")
        }
        | rows
      ])
    end
  end

  defp pending_roles do
    result =
      Repo.query!("""
      SELECT role, sum(amount)::bigint FROM (
        SELECT 'source' AS role, COUNT(*) AS amount FROM cms.interaction_events WHERE wakeup_pending
        UNION ALL SELECT consumer, COUNT(*) FROM cms.interaction_todos WHERE status NOT IN ('done','terminated') GROUP BY consumer
        UNION ALL SELECT consumer, COUNT(*) FROM cms.interaction_consumer_progress WHERE status <> 'terminated' AND requested > applied GROUP BY consumer
      ) pending GROUP BY role
      """)

    Map.new(result.rows, fn [role, count] -> {role, count} end)
  end

  defp pending_count, do: pending_roles() |> Map.values() |> Enum.sum()

  defp await_drain(deadline) do
    cond do
      pending_count() == 0 ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(200)
        await_drain(deadline)
    end
  end

  defp percentiles([]), do: %{}

  defp percentiles(values) do
    ordered = Enum.sort(values)

    Map.new([50, 95, 99], fn p ->
      {"p#{p}", Enum.at(ordered, ceil(length(ordered) * p / 100) - 1)}
    end)
  end
end
