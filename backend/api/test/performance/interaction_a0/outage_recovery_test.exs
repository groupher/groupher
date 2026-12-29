Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/test-response.exs", __DIR__)

defmodule InteractionA0.OutageRecoveryTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote}
  alias CMS.Model.Interaction.RoaringBitmap, as: Bitmap
  alias InteractionA0.BackgroundRepo, as: Bg
  require Bitmap
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_OUTAGE_RECOVERY") != "1"
  @moduletag timeout: 480_000
  @query "query A0OrdinaryRead($community: String!, $thread: Thread!, $innerIds: [ID!]!) { articleStats(community: $community, thread: $thread, innerIds: $innerIds) { community thread innerId upvotesCount } }"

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

    :ok
  end

  test "one logical hour transport backlog catches up under independent ordinary GraphQL reads" do
    {:ok, owner} = user()
    {:ok, actor} = user()
    {:ok, community} = mock_community(owner)

    targets =
      for _ <- 1..74 do
        {_, article, _, _} = mock_article(:post, community, owner)
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        %{
          id: article.id,
          path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
        }
      end

    [hot, ordinary | cold] = targets
    consumers = [hot | cold]
    ids = Enum.map(consumers, & &1.id)
    for target <- consumers, do: add(target, actor)
    assert Repo.aggregate(from(e in "a0_boundary_events"), :count) == 73
    refute Repo.exists?(from(s in "a0_boundary_stats"))
    baseline = for _ <- 1..100, do: paced_read(ordinary, actor)
    epoch = DateTime.add(DateTime.utc_now(), -3600, :second)

    for target <- consumers do
      count = if target.id == hot.id, do: 712_800, else: 100
      fact = Repo.get_by!(ArticleUpvote, article_id: target.id, user_id: actor.id)

      assert {1, _} =
               Repo.update_all(
                 from(e in "a0_boundary_events",
                   where: e.article_id == type(^target.id, Ecto.UUID)
                 ),
                 set: [occurred_at: epoch]
               )

      for first <- 1..(count - 1)//4000 do
        rows =
          for index <- first..min(first + 3999, count - 1) do
            %{
              event_id: Ecto.UUID.bingenerate(),
              operation_ref: Ecto.UUID.bingenerate(),
              article_id: Ecto.UUID.dump!(target.id),
              actor_id: actor.id,
              fact_id: fact.id,
              action: "add",
              occurred_at: DateTime.add(epoch, div(index * 3_600_000_000, count), :microsecond),
              dispatched: false,
              stats_applied: false,
              experiment_group: "g4"
            }
          end

        assert {n, _} = Repo.insert_all("a0_boundary_events", rows)
        assert n == length(rows)
      end
    end

    before = counts()
    assert before == %{sources: 720_000, undispatched: 720_000, todos: 0, undone: 0, previews: 0}
    report_path = System.fetch_env!("A0_OUTAGE_REPORT")

    File.write!(
      report_path <> ".before.json",
      Jason.encode!(%{
        counts: before,
        logical_epoch: epoch,
        hot: hot.id,
        targets: ids,
        baseline: baseline
      }) <> "\n"
    )

    telemetry_id = {__MODULE__, make_ref()}
    sql_counts = :counters.new(2, [])

    :ok =
      :telemetry.attach_many(
        telemetry_id,
        [
          Repo.config()[:telemetry_prefix] ++ [:query],
          Bg.config()[:telemetry_prefix] ++ [:query]
        ],
        fn _, _, meta, counter ->
          :counters.add(counter, if(meta.repo == Repo, do: 1, else: 2), 1)
        end,
        sql_counts
      )

    on_exit(fn -> :telemetry.detach(telemetry_id) end)
    started = now()
    scanner = start_supervised!({InteractionA0.BackgroundScanner, group: :g4, poll_ms: 50})
    {finished, reads} = recover(ordinary, actor, started, started + 120_000_000, [])
    recovered_us = now() - started
    assert Process.alive?(scanner)
    stop_supervised!(InteractionA0.BackgroundScanner)
    :telemetry.detach(telemetry_id)
    after_counts = counts()
    failures = InteractionA0.ConsumerProgress.metrics(ids)
    consistency = consistency(ids, actor.id)
    ratio = percentile(reads, 0.95) / max(1, percentile(baseline, 0.95))

    report = %{
      logical_outage_seconds: 3600,
      fixture_events_per_second: 200,
      source_events: 720_000,
      hot_events: 712_800,
      ordinary_events: 7200,
      hot_targets: 1,
      ordinary_targets: 72,
      real_graphql_changes: 73,
      synthetic_transport_events: 719_927,
      scope:
        "一小时逻辑传输积压，不实际等待一小时；73个真实GraphQL/Fact/Receipt来源加合成调度夹具，重复add载荷仅用于派发/确认压力，不冒充72万次有效业务变化。源发生时间在隔离夹具内回拨；未修改生产时钟或协议。",
      pools: %{foreground: 20, background: 2},
      dispatcher: "current G4 default FIFO, domain ConsumerProgress enabled",
      baseline_reads_us: baseline,
      recovery_reads_us: Enum.reverse(reads),
      baseline_p95_us: percentile(baseline, 0.95),
      recovery_p95_us: percentile(reads, 0.95),
      ordinary_read_p95_ratio: ratio,
      catchup_completed: finished,
      catchup_budget_passed: finished and recovered_us <= 120_000_000,
      catchup_us: if(finished, do: recovered_us),
      observed_us: recovered_us,
      recovery_sql: %{
        foreground_repo: :counters.get(sql_counts, 1),
        background_repo: :counters.get(sql_counts, 2),
        scope: "恢复启动至停止scanner；包含定时观察与普通读取，排除夹具和最终完整性检查"
      },
      before: before,
      after: after_counts,
      domain_failures: failures,
      final_consistency: consistency,
      thresholds: %{catchup_us_max: 120_000_000, ordinary_read_p95_ratio_max: 2.0},
      new_source_input_during_recovery: 0,
      missing: [
        "precise commit-to-visible publication samples",
        "attributable WAL",
        "whole-server CPU"
      ]
    }

    File.write!(report_path, Jason.encode!(report) <> "\n")

    assert finished and recovered_us <= 120_000_000,
           "logical hour recovery exceeded frozen120s; observations retained"

    assert ratio <= 2.0, "ordinary read p95 exceeds frozen2x; observations retained"
    assert failures.failure_count == 0

    assert after_counts == %{
             sources: 720_000,
             undispatched: 0,
             todos: 720_000,
             undone: 0,
             previews: 0
           }

    assert length(consistency) == 73 and Enum.all?(consistency, & &1.consistent)
  end

  defp add(target, actor) do
    doc = File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

    body =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: doc,
        operationName: "UpvotePost",
        variables: %{article: target.path, commandId: Ecto.UUID.generate()}
      })
      |> InteractionA0.TestResponse.consume()
      |> json_response(200)

    assert body["errors"] in [nil, []]
    assert body["data"]["upvotePost"]["reactionOutcome"] == "CHANGED"
    assert body["data"]["upvotePost"]["interactionState"]["viewerHasUpvoted"]
  end

  defp paced_read(target, actor) do
    started = now()

    body =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: @query,
        operationName: "A0OrdinaryRead",
        variables: %{
          community: target.path.community,
          thread: "POST",
          innerIds: [target.path.innerId]
        }
      })
      |> InteractionA0.TestResponse.consume()
      |> json_response(200)

    elapsed = now() - started
    assert body["errors"] in [nil, []]
    assert [row] = body["data"]["articleStats"]
    assert row["innerId"] == target.path.innerId and row["upvotesCount"] == 0
    Process.sleep(max(0, div(50_000 - elapsed, 1000)))
    elapsed
  end

  defp recover(target, actor, started, deadline, reads) do
    if now() >= deadline do
      {false, reads}
    else
      reading = paced_read(target, actor)

      if pending?() do
        if rem(length(reads), 20) == 0 do
          File.write!(
            System.fetch_env!("A0_OUTAGE_REPORT") <> ".progress.json",
            Jason.encode!(%{elapsed_us: now() - started, read_samples: length(reads) + 1}) <> "\n"
          )
        end

        recover(target, actor, started, deadline, [reading | reads])
      else
        {true, [reading | reads]}
      end
    end
  end

  defp pending? do
    Bg.exists?(from(e in "a0_boundary_events", where: e.dispatched == false)) or
      Bg.exists?(from(t in "a0_boundary_todos", where: t.done == false)) or
      Bg.exists?(from(p in "a0_boundary_previews", where: p.requested > p.applied))
  end

  defp counts do
    %{
      sources: Repo.aggregate(from(e in "a0_boundary_events"), :count),
      undispatched:
        Repo.aggregate(from(e in "a0_boundary_events", where: e.dispatched == false), :count),
      todos: Repo.aggregate(from(t in "a0_boundary_todos"), :count),
      undone: Repo.aggregate(from(t in "a0_boundary_todos", where: t.done == false), :count),
      previews:
        Repo.aggregate(from(p in "a0_boundary_previews", where: p.requested > p.applied), :count)
    }
  end

  defp consistency(ids, actor) do
    Repo.all(
      from(f in ArticleUpvote,
        left_join: s in "a0_boundary_stats",
        on: s.article_id == f.article_id,
        left_join: p in "a0_boundary_previews",
        on: p.article_id == f.article_id,
        where: f.article_id in ^ids and f.user_id == ^actor,
        select: %{
          target: f.article_id,
          count: s.count,
          cardinality: fragment("rb64_cardinality(?)", s.user_ids),
          included: Bitmap.contains(s.user_ids, f.user_id),
          requested: p.requested,
          applied: p.applied,
          members: p.members
        }
      )
    )
    |> Enum.map(fn row ->
      Map.put(
        row,
        :consistent,
        row.count == 1 and row.cardinality == 1 and row.included and
          row.requested == row.applied and length(row.members || []) == 1
      )
    end)
  end

  defp percentile([], _), do: 0

  defp percentile(rows, fraction),
    do: rows |> Enum.sort() |> Enum.at(ceil(length(rows) * fraction) - 1)

  defp now, do: System.monotonic_time(:microsecond)

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "o" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
