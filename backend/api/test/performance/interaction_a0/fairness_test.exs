Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/fairness.exs", __DIR__)

defmodule InteractionA0.FairnessTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote}
  alias InteractionA0.BackgroundRepo, as: Bg
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or System.get_env("A0_FAIRNESS") != "1"
  @moduletag timeout: 900_000
  @backlog String.to_integer(System.get_env("A0_FAIRNESS_BACKLOG", "1000"))
  @ordinary_query "query A0OrdinaryRead($community: String!, $thread: Thread!, $innerIds: [ID!]!) { articleStats(community: $community, thread: $thread, innerIds: $innerIds) { community thread innerId upvotesCount } }"

  setup_all do
    assert String.contains?(File.cwd!(), "/interaction-async-a0/groupher/backend/api")
    assert @backlog in [1000, 10_000, 1_000_000]
    if @backlog == 1_000_000, do: assert(System.get_env("A0_FAIRNESS_MILLION") == "1")
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    Ecto.Migrator.up(Repo, 20_991_218_000_009, InteractionA0.FairnessMigration, log: false)

    start_supervised!(
      {Oban,
       name: :a0_fair_oban,
       repo: Bg,
       prefix: InteractionA0.Runtime.jobs_prefix(),
       testing: :disabled,
       plugins: [],
       queues: [a0_fair_dispatch: 2, a0_fair_stats: 2, a0_fair_preview: 1]}
    )

    :ok
  end

  test "indexed rotation and ready discovery publish cold targets during real hot domain backlog" do
    report = System.fetch_env!("A0_FAIRNESS_REPORT")
    refute File.exists?(report)

    rows =
      for strategy <- ["rotation", "ready"] do
        {:ok, owner} = user()
        {:ok, actor} = user()
        {:ok, community} = mock_community(owner)

        targets =
          for _ <- 1..4 do
            {_, article, _, _} = mock_article(:post, community, owner)

            binding =
              Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

            %{
              article: article,
              path: %{
                community: community.slug,
                thread: "POST",
                innerId: to_string(binding.inner_id)
              }
            }
          end

        [hot, cold1, cold2, ordinary] = Enum.sort_by(targets, & &1.article.id)
        consumers = [hot, cold1, cold2]
        ids = Enum.map(consumers, & &1.article.id)
        request(hot, actor)
        hot_fact = Repo.get_by!(ArticleUpvote, article_id: hot.article.id, user_id: actor.id)
        prepare_backlog(hot.article.id, actor.id, hot_fact.id, @backlog)
        run = Ecto.UUID.generate()
        cold_started = DateTime.utc_now()
        request(cold1, actor)
        request(cold2, actor)
        plan_query = InteractionA0.Fairness.pending_query("dispatch", ids)

        plan_query =
          from(e in plan_query, where: e.article_id > type(^hot.article.id, Ecto.UUID), limit: 1)

        next_target_plan =
          Ecto.Adapters.SQL.explain(Bg, :all, plan_query,
            analyze: true,
            buffers: true,
            format: :map
          )

        next_target_plan =
          case next_target_plan do
            {:ok, plan} -> plan
            plan -> plan
          end

        baseline_reads = for _ <- 1..5, do: ordinary_read(ordinary, actor)
        table = :ets.new(__MODULE__, [:set, :public, write_concurrency: true])
        :ets.insert(table, {:queries, 0, 0, 0})
        telemetry = {__MODULE__, run}

        :ok =
          :telemetry.attach(
            telemetry,
            Bg.config()[:telemetry_prefix] ++ [:query],
            fn _, m, meta, t ->
              modified =
                case meta.result do
                  {:ok, %{command: command, num_rows: n}}
                  when command in [:insert, :update, :delete] ->
                    n

                  _ ->
                    0
                end

              :ets.update_counter(t, :queries, [{2, 1}, {3, m[:query_time] || 0}, {4, modified}])
            end,
            table
          )

        scanner_id = {:fairness_scanner, run}

        scanner =
          start_supervised!(
            Supervisor.child_spec(
              {InteractionA0.FairnessScanner, run: run, strategy: strategy, targets: ids},
              id: scanner_id
            )
          )

        producer = Task.async(fn -> hot_input(hot.article.id, actor.id, hot_fact.id, 0) end)
        background_started = System.monotonic_time(:microsecond)

        try do
          {visible, probes} =
            await_visible(
              [cold1, cold2],
              actor,
              ordinary,
              [],
              System.monotonic_time(:millisecond) + 15_000
            )

          first_visible_us = System.monotonic_time(:microsecond) - background_started
          assert Process.alive?(scanner)

          more_probes =
            for _ <- 1..15 do
              result = ordinary_read(ordinary, actor)
              Process.sleep(200)
              result
            end

          send(producer.pid, :stop)
          added = Task.await(producer, 30_000)
          drain_start = System.monotonic_time(:microsecond)
          await_drained(ids, System.monotonic_time(:millisecond) + 180_000)
          drain_us = System.monotonic_time(:microsecond) - drain_start
          stop_supervised!(scanner_id)
          await_jobs(run, System.monotonic_time(:millisecond) + 10_000)
          :telemetry.detach(telemetry)
          [{:queries, sql_count, query_time, modifications}] = :ets.lookup(table, :queries)

          services =
            Bg.all(
              from(s in "a0_fair_services",
                where: s.run_id == type(^run, Ecto.UUID),
                order_by: s.id,
                select:
                  map(s, [:stage, :article_id, :units, :started_at, :finished_at, :job_id, :lane])
              )
            )

          services =
            Enum.map(services, fn row ->
              Map.update!(row, :article_id, &InteractionA0.Background.uuid/1)
            end)

          expected = @backlog + added + 3
          dispatched = Enum.filter(services, &(&1.stage == "dispatch"))
          published = Enum.filter(services, &(&1.stage == "stats"))
          assert Enum.sum(Enum.map(dispatched, & &1.units)) == expected
          assert Enum.sum(Enum.map(published, & &1.units)) == expected

          assert Bg.aggregate(
                   from(t in "a0_boundary_todos",
                     where: t.article_id in type(^ids, {:array, Ecto.UUID})
                   ),
                   :count
                 ) == expected

          assert Enum.all?(consumers, fn target -> stats(target.article.id) == 1 end)

          row = %{
            strategy: strategy,
            run: run,
            backlog_events: @backlog,
            synthetic_hot_appended: added,
            total_source_events: expected,
            cold_started: cold_started,
            first_visible_observation_us: first_visible_us,
            cold_publications: visible,
            stop_input_drain_us: drain_us,
            background_sql_count: sql_count,
            background_query_us: System.convert_time_unit(query_time, :native, :microsecond),
            background_modified_rows: modifications,
            ordinary_read_baseline_us: baseline_reads,
            ordinary_read_during_input_us: probes ++ more_probes,
            next_target_plan: next_target_plan,
            services: services,
            dispatch_lanes: Enum.uniq(Enum.map(dispatched, & &1.lane)),
            source_event_shape:
              "synthetic hot repetitions of one real Fact; cold events from real GraphQL Receipt/Gate/Fact; not effective-interaction cost"
          }

          File.write!(report <> ".ndjson", Jason.encode!(row) <> "\n", [:append])

          {deleted_todos, _} =
            Bg.delete_all(
              from(t in "a0_boundary_todos",
                where: t.article_id in type(^ids, {:array, Ecto.UUID})
              )
            )

          {deleted_events, _} =
            Bg.delete_all(
              from(e in "a0_boundary_events",
                where: e.article_id in type(^ids, {:array, Ecto.UUID})
              )
            )

          assert deleted_todos == expected and deleted_events == expected
          Map.put(row, :fixture_cleanup, %{events: deleted_events, todos: deleted_todos})
        after
          if Process.alive?(producer.pid), do: send(producer.pid, :stop)
          if Process.alive?(scanner), do: stop_supervised!(scanner_id)
          :telemetry.detach(telemetry)
          :ets.delete(table)
        end
      end

    File.write!(
      report,
      Jason.encode!(%{
        rows: rows,
        limitations: [
          "one ordered pair; no strategy winner claimed",
          "queue stress hot repetitions are not distinct valid interactions",
          "candidate published model read-back; unrelated native article for ordinary GraphQL read",
          "stage cursor serializes two Dispatcher workers; no parallel throughput claim",
          "SQL excludes preparation and cleanup; WAL CPU exact connection occupancy unmeasured"
        ]
      }) <> "\n"
    )
  end

  defp prepare_backlog(target, actor, fact, count) do
    for first <- 1..count//5000 do
      rows = for _ <- first..min(first + 4999, count), do: event(target, actor, fact)
      assert {n, _} = Repo.insert_all("a0_boundary_events", rows)
      assert n == length(rows)
    end
  end

  defp event(target, actor, fact) do
    %{
      event_id: Ecto.UUID.bingenerate(),
      operation_ref: Ecto.UUID.bingenerate(),
      article_id: Ecto.UUID.dump!(target),
      actor_id: actor,
      fact_id: fact,
      action: "add",
      occurred_at: DateTime.utc_now(),
      dispatched: false,
      stats_applied: false,
      experiment_group: "g4"
    }
  end

  defp hot_input(target, actor, fact, count) do
    receive do
      :stop -> count
    after
      20 ->
        {100, _} =
          Repo.insert_all("a0_boundary_events", for(_ <- 1..100, do: event(target, actor, fact)))

        hot_input(target, actor, fact, count + 100)
    end
  end

  defp request(target, actor) do
    doc = File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: doc,
        operationName: "UpvotePost",
        variables: %{article: target.path, commandId: Ecto.UUID.generate()}
      })
      |> json_response(200)

    assert response["errors"] in [nil, []], inspect(response)
    assert response["data"]["upvotePost"]["reactionOutcome"] == "CHANGED"
  end

  defp stats(target) do
    Bg.one(
      from(s in "a0_boundary_stats",
        where: s.article_id == type(^target, Ecto.UUID),
        select: s.count
      )
    )
  end

  defp await_visible(targets, actor, ordinary, probes, deadline) do
    rows =
      for target <- targets do
        Bg.one(
          from(p in "a0_boundary_previews",
            where: p.article_id == type(^target.article.id, Ecto.UUID),
            select: %{
              members: p.members,
              requested: p.requested,
              applied: p.applied,
              published_at: p.published_at
            }
          )
        )
      end

    if Enum.all?(Enum.zip(targets, rows), fn {target, row} ->
         row && row.applied > 0 && row.applied == row.requested && stats(target.article.id) == 1 &&
           Enum.any?(row.members, &(&1["id"] == actor.id and &1["login"] == actor.login))
       end) do
      visible =
        Enum.zip(targets, rows)
        |> Enum.map(fn {target, row} ->
          Map.put(row, :article_id, target.article.id)
        end)

      {visible, Enum.reverse(probes)}
    else
      assert System.monotonic_time(:millisecond) < deadline,
             "cold target did not reach both publications"

      probe = ordinary_read(ordinary, actor)
      Process.sleep(20)
      await_visible(targets, actor, ordinary, [probe | probes], deadline)
    end
  end

  defp ordinary_read(target, actor) do
    started = System.monotonic_time(:microsecond)
    vars = %{community: target.path.community, thread: "POST", innerIds: [target.path.innerId]}

    response =
      simu_conn(:user, actor)
      |> put_private(:a0_group, :g4)
      |> post("/graphql", %{
        query: @ordinary_query,
        operationName: "A0OrdinaryRead",
        variables: vars
      })
      |> json_response(200)

    assert response["errors"] in [nil, []], inspect(response)
    assert [row] = response["data"]["articleStats"]
    assert row["innerId"] == target.path.innerId and row["upvotesCount"] == 0
    System.monotonic_time(:microsecond) - started
  end

  defp await_drained(ids, deadline) do
    pending =
      for stage <- ["dispatch", "stats", "preview"],
          do: Bg.exists?(InteractionA0.Fairness.pending_query(stage, ids))

    if Enum.any?(pending) do
      assert System.monotonic_time(:millisecond) < deadline,
             "fairness backlog failed to drain within 180s"

      Process.sleep(50)
      await_drained(ids, deadline)
    end
  end

  defp await_jobs(run, deadline) do
    pending =
      Bg.exists?(
        from(j in Oban.Job,
          prefix: "a0_boundary_jobs",
          where:
            fragment("?->>'run'", j.args) == ^run and
              j.state in ["available", "executing", "scheduled", "retryable"]
        )
      )

    if pending do
      assert System.monotonic_time(:millisecond) < deadline, "own fairness jobs remain"
      Process.sleep(20)
      await_jobs(run, deadline)
    end
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "f" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
