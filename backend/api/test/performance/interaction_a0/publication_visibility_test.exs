Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)

defmodule InteractionA0.PublicationVisibilityTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias InteractionA0.BackgroundRepo, as: Bg
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_VISIBILITY") != "1"
  @moduletag timeout: 120_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    start_supervised!(
      {Oban,
       name: :a0_boundary_oban,
       repo: Bg,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       testing: :disabled,
       plugins: [],
       queues: [a0_boundary_dispatch: 1, a0_boundary_stats: 2, a0_boundary_preview: 1]}
    )

    start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    :ok
  end

  test "one real input every two seconds becomes committed Stats and Preview without further input" do
    {:ok, owner} = user()
    {:ok, community} = mock_community(owner)

    targets =
      for _ <- 1..3 do
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        }
      end

    actors =
      for _ <- 1..12 do
        {:ok, actor} = user()
        actor
      end

    {rows, _} =
      Enum.map_reduce(1..12, nil, fn n, previous ->
        if previous do
          remaining = previous + 2_000_000 - now()
          if remaining > 0, do: Process.sleep(div(remaining + 999, 1000))
        end

        target = Enum.at(targets, rem(n - 1, 3))
        actor = Enum.at(actors, n - 1)
        expected = div(n - 1, 3) + 1
        started = now()
        command = request(target.path, actor)
        returned = now()

        bounds =
          observe(
            target.id,
            actor.id,
            expected,
            started,
            returned,
            %{
              stats: nil,
              preview: nil,
              last_stats_absent: returned,
              last_preview_absent: returned
            },
            now() + 5_000_000
          )

        {Map.merge(bounds, %{
           sample: n,
           target: target.id,
           expected: expected,
           actor_id: actor.id,
           command_id: command,
           request_started_us: started,
           response_returned_us: returned
         }), started}
      end)

    summaries =
      for model <- [:stats, :preview], into: %{} do
        valid = Enum.filter(rows, &(not is_nil(&1[model])))

        {model,
         %{
           count: length(valid),
           p50_upper_ms: percentile(valid, model, 0.5),
           p95_upper_ms: percentile(valid, model, 0.95),
           p99_upper_ms: percentile(valid, model, 0.99)
         }}
      end

    ids = Enum.map(targets, & &1.id)

    pending_sources =
      Repo.aggregate(
        from(e in "a0_boundary_events",
          where: e.article_id in type(^ids, {:array, Ecto.UUID}) and e.dispatched == false
        ),
        :count
      )

    pending_todos =
      Repo.aggregate(
        from(t in "a0_boundary_todos",
          where: t.article_id in type(^ids, {:array, Ecto.UUID}) and t.done == false
        ),
        :count
      )

    failures = InteractionA0.ConsumerProgress.metrics(ids)
    commands = Enum.map(rows, & &1.command_id)
    receipts = Repo.aggregate(from(r in CommandReceipt, where: r.command_id in ^commands), :count)

    events =
      Repo.aggregate(
        from(e in "a0_boundary_events",
          where: e.article_id in type(^ids, {:array, Ecto.UUID})
        ),
        :count
      )

    facts =
      for target <- targets do
        Repo.aggregate(from(f in ArticleUpvote, where: f.article_id == ^target.id), :count)
      end

    report = %{
      rows: rows,
      summaries: summaries,
      pending_sources: pending_sources,
      receipts: receipts,
      source_events: events,
      final_fact_counts: facts,
      pending_todos: pending_todos,
      failures: failures,
      poll_ms: 10,
      input_interval_ms: 2000,
      scope: "真实 GraphQL + 实际 Oban/Scanner + 普通前台 Repo 独立读回隔离 Stats/Preview；不是 A5 公共查询/UI 验收",
      timing:
        "commit 位于请求开始与响应返回之间；首次可见读回结束-请求开始是延迟上界；此前未见读的开始-响应返回是下界；不使用事务内 published_at 假装 commit 时间",
      limits: "12个低频样本，3个新目标各4人；百分位为观测上界样本分位，不能外推高压或百万积压"
    }

    File.write!(System.fetch_env!("A0_VISIBILITY_REPORT"), Jason.encode!(report) <> "\n")
    assert summaries.stats.count == 12 and summaries.preview.count == 12
    assert pending_sources == 0 and pending_todos == 0 and failures.failure_count == 0
    assert receipts == 12 and events == 12 and facts == [4, 4, 4]

    budget =
      Path.expand(
        "../../../../../docs/feature/interaction/roadmap/async-reaction-stats-a0/evidence/decision-budget-v1.json",
        __DIR__
      )
      |> File.read!()
      |> Jason.decode!()

    p = budget["publication"]
    assert summaries.stats.p95_upper_ms <= p["stats_commit_to_visible_p95_ms_max"]
    assert summaries.stats.p99_upper_ms <= p["stats_commit_to_visible_p99_ms_max"]
    assert summaries.preview.p95_upper_ms <= p["preview_commit_to_visible_p95_ms_max"]
    assert summaries.preview.p99_upper_ms <= p["preview_commit_to_visible_p99_ms_max"]

    assert Enum.all?(rows, fn row ->
             row.stats.upper_ms <= p["sparse_final_flush_ms_max"] and
               row.preview.upper_ms <= p["sparse_final_flush_ms_max"]
           end)
  end

  defp observe(target, actor, expected, started, returned, acc, deadline) do
    s_start = now()

    stats =
      Repo.one(
        from(s in "a0_boundary_stats",
          where: s.article_id == type(^target, Ecto.UUID),
          select: %{count: s.count, cardinality: fragment("rb64_cardinality(?)", s.user_ids)}
        )
      )

    s_end = now()

    acc =
      if stats == %{count: expected, cardinality: expected} do
        if acc.stats,
          do: acc,
          else: Map.put(acc, :stats, bound(acc.last_stats_absent, s_end, started, returned))
      else
        Map.put(acc, :last_stats_absent, s_start)
      end

    p_start = now()

    preview =
      Repo.one(
        from(p in "a0_boundary_previews",
          where: p.article_id == type(^target, Ecto.UUID),
          select: %{requested: p.requested, applied: p.applied, members: p.members}
        )
      )

    p_end = now()

    visible =
      preview && preview.requested == preview.applied && length(preview.members) == expected &&
        Enum.any?(preview.members, &(&1["user_id"] == actor))

    acc =
      if visible do
        if acc.preview,
          do: acc,
          else: Map.put(acc, :preview, bound(acc.last_preview_absent, p_end, started, returned))
      else
        Map.put(acc, :last_preview_absent, p_start)
      end

    cond do
      acc.stats && acc.preview ->
        acc

      now() >= deadline ->
        Map.put(acc, :timeout, true)

      true ->
        Process.sleep(10)
        observe(target, actor, expected, started, returned, acc, deadline)
    end
  end

  defp bound(absent, seen, started, returned),
    do: %{
      lower_ms: max(0, absent - returned) / 1000,
      upper_ms: (seen - started) / 1000,
      observed_us: seen
    }

  defp percentile([], _, _), do: nil

  defp percentile(rows, model, fraction),
    do:
      rows
      |> Enum.map(& &1[model].upper_ms)
      |> Enum.sort()
      |> Enum.at(ceil(length(rows) * fraction) - 1)

  defp now, do: System.monotonic_time(:microsecond)

  defp request(path, actor) do
    document =
      File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

    command = Ecto.UUID.generate()

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: document,
        operationName: "UpvotePost",
        variables: %{article: path, commandId: command}
      })
      |> json_response(200)

    assert response["errors"] in [nil, []], inspect(response)
    assert response["data"]["upvotePost"]["reactionOutcome"] == "CHANGED"
    command
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "v" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
