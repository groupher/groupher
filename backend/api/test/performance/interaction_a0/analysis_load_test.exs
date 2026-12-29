Code.require_file("../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

defmodule InteractionA0.AnalysisLoadTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  alias InteractionA0.Analysis, as: A
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_ANALYSIS_LOAD") != "1"
  @moduletag timeout: 900_000
  @backlog 10_000
  @historical_net div(@backlog * 3, 5)
  @final_history @historical_net + 1

  setup_all do
    cfg = GroupherServer.Repo.config()
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert cfg[:database] == target[:database]
    assert String.ends_with?(cfg[:database], "_test")

    config =
      Keyword.merge(cfg,
        pool: DBConnection.ConnectionPool,
        pool_size: 6,
        telemetry_prefix: [:interaction_a0, :analysis_load]
      )

    Application.put_env(:groupher_server, Repo, config)
    on_exit(fn -> Application.delete_env(:groupher_server, Repo) end)
    start_supervised!({Repo, config})
    Ecto.Migrator.up(Repo, 20_991_218_000_003, InteractionA0.AnalysisMigration, log: false)
    Ecto.Migrator.up(Repo, 20_991_218_000_006, InteractionA0.AnalysisArchiveMigration, log: false)

    Ecto.Migrator.up(Repo, 20_991_218_000_008, InteractionA0.AnalysisPendingIndexMigration,
      log: false
    )

    # The interrupted first run retains a real, partially consumed large cohort.
    # Re-explain that same query after the index, without consuming its events.
    prior = Repo.one(from(p in "a0_analysis_progress", select: max(p.target_id)))

    if prior && A.pending?(prior) do
      query =
        from(e in "a0_analysis_events",
          where: e.target_id == ^prior and e.consumed == false,
          order_by: e.id,
          limit: 500,
          select: %{id: e.id, hour: e.hour, delta: e.delta},
          lock: "FOR UPDATE"
        )

      plan =
        Ecto.Adapters.SQL.explain(Repo, :all, query, analyze: true, buffers: true, format: :map)

      File.write!(
        System.fetch_env!("A0_ANALYSIS_LOAD_REPORT") <> ".prior-backlog-after-index.json",
        Jason.encode!(%{target: prior, plan: plan}) <> "\n"
      )
    end

    :ok
  end

  test "logical hour backlog with continuous current input and late repair" do
    report = System.fetch_env!("A0_ANALYSIS_LOAD_REPORT")
    File.write!(report <> ".ndjson", "")

    rows =
      for strategy <- [:immediate, :merged] do
        target = System.system_time(:microsecond) + System.unique_integer([:positive])
        A.init(target, 0)
        assert {:ok, 0} = A.checkpoint(target, 24)
        storage_before = storage()

        # 逻辑暂停一小时的 10,000 条事件；批量准备不计恢复耗时。
        # every fixture row has the same immutable event shape as append/4.
        for first <- 1..@backlog//5000 do
          rows =
            for i <- first..min(first + 4999, @backlog) do
              %{
                event_id: Ecto.UUID.bingenerate(),
                target_id: target,
                hour: rem(i, 24),
                delta: if(rem(i, 5) == 0, do: -1, else: 1),
                consumed: false
              }
            end

          count = length(rows)
          assert {^count, _} = Repo.insert_all("a0_analysis_events", rows)
        end

        assert {:ok, %{status: :partial, value: nil}} = A.read(target, 24)

        query =
          from(e in "a0_analysis_events",
            where: e.target_id == ^target and e.consumed == false,
            order_by: e.id,
            limit: 500,
            select: %{id: e.id, hour: e.hour, delta: e.delta},
            lock: "FOR UPDATE"
          )

        plan =
          Ecto.Adapters.SQL.explain(Repo, :all, query, analyze: true, buffers: true, format: :map)

        table = :ets.new(__MODULE__, [:set, :public, write_concurrency: true])
        :ets.insert(table, {:queries, 0, 0, 0, 0, 0})
        ref = {__MODULE__, make_ref()}

        :ok =
          :telemetry.attach(
            ref,
            Repo.config()[:telemetry_prefix] ++ [:query],
            fn _, m, _, t ->
              :ets.update_counter(t, :queries, [
                {2, 1},
                {3, m[:query_time] || 0},
                {4, if(is_integer(m[:query_time]), do: 1, else: 0)},
                {5, m[:queue_time] || 0},
                {6, if(is_integer(m[:queue_time]), do: 1, else: 0)}
              ])
            end,
            table
          )

        # Fail before recovery if the collector isn't attached to the actual prefix.
        assert Repo.one(
                 from(p in "a0_analysis_progress",
                   where: p.target_id == ^target,
                   select: p.target_id
                 )
               ) == target

        assert [{:queries, observed, _, _, _, _}] = :ets.lookup(table, :queries)
        assert observed > 0
        started = System.monotonic_time(:microsecond)
        child = {strategy, target}

        recovery =
          start_supervised!(
            Supervisor.child_spec(
              {InteractionA0.AnalysisRecovery,
               target: target,
               cutoff: 48,
               batch: 500,
               strategy: strategy,
               poll_ms: 10,
               max_defer_ms: 500},
              id: child
            )
          )

        try do
          parent = self()
          writer = Task.async(fn -> produce_until_stopped(target, parent) end)
          assert_receive {:producer_started, writer_pid}, 5000

          await(fn ->
            A.read(target, 24) == {:ok, %{status: :complete, value: @historical_net}}
          end)

          catchup_us = System.monotonic_time(:microsecond) - started
          send(writer_pid, :stop)
          producer = Task.await(writer, 30_000)
          producer_stopped_at = System.monotonic_time(:microsecond)
          first_total = @historical_net + producer.events
          final_total = first_total + 51

          await(fn ->
            not A.pending?(target) and
              A.read(target, 48) == {:ok, %{status: :complete, value: first_total}}
          end)

          post_input_drain_us = System.monotonic_time(:microsecond) - producer_stopped_at

          # Separate late-history repair while a real producer continues today.
          today = Task.async(fn -> produce(target, 25, 50, 5) end)
          assert {:ok, 1} = A.append(target, 1, 1)
          Task.await(today, 30_000)

          await(fn ->
            not A.pending?(target) and
              A.read(target, 48) == {:ok, %{status: :complete, value: final_total}}
          end)

          assert {:ok, %{status: :complete, value: @final_history}} = A.read(target, 24)
          assert A.pending(target) == 0
          metrics = InteractionA0.AnalysisRecovery.metrics(recovery)
          assert metrics.consumed == @backlog + producer.events + 51
          assert Enum.all?(metrics.intervals, fn i -> i.last - i.first <= 168 end)
          stop_supervised!(child)
          :telemetry.detach(ref)

          [{:queries, count, query_time, query_samples, queue_time, queue_samples}] =
            :ets.lookup(table, :queries)

          assert count > 0 and query_samples > 0

          result = %{
            strategy: strategy,
            backlog_events: @backlog,
            logical_pause_seconds: 3600,
            historical_net: @historical_net,
            today_input: producer,
            catchup_us: catchup_us,
            final_yesterday: @final_history,
            final_total: final_total,
            post_input_drain_us: post_input_drain_us,
            metrics: metrics,
            query_count: count,
            query_us: System.convert_time_unit(query_time, :native, :microsecond),
            query_time_samples: query_samples,
            queue_us:
              if(queue_samples > 0,
                do: System.convert_time_unit(queue_time, :native, :microsecond)
              ),
            queue_time_samples: queue_samples,
            storage_before: storage_before,
            storage_after: storage(),
            event_claim_plan: plan
          }

          File.write!(report <> ".ndjson", Jason.encode!(result) <> "\n", [:append])
          result
        after
          :telemetry.detach(ref)
          :ets.delete(table)
          if Process.alive?(recovery), do: stop_supervised!(child)
        end
      end

    File.write!(
      report,
      Jason.encode!(%{
        rows: rows,
        scope:
          "Analysis-only logical-hour recovery; immutable bulk backlog plus actual append/4 current producers; not real Interaction or one hour wall-clock pause",
        query_scope:
          "all AnalysisRepo query and queue telemetry during recovery, including correctness probes; query time is not exact connection occupancy",
        storage_scope:
          "physical bytes of all prototype Analysis tables including indexes/TOAST; ordered runs retain earlier cohort, so deltas are not isolated per-cohort storage costs",
        missing: [
          "total database CPU",
          "exact connection occupancy",
          "production retention cleanup"
        ]
      }) <> "\n"
    )
  end

  defp produce_until_stopped(target, parent) do
    started = System.monotonic_time(:microsecond)
    assert {:ok, 1} = A.append(target, 25, 1)
    send(parent, {:producer_started, self()})
    produce_until_stopped(target, started, 1)
  end

  defp produce_until_stopped(target, started, count) do
    receive do
      :stop ->
        %{
          events: count,
          elapsed_us: System.monotonic_time(:microsecond) - started,
          requested_spacing_ms: 5,
          stop_reason: :historical_catchup
        }
    after
      5 ->
        assert {:ok, 1} = A.append(target, 25, 1)
        produce_until_stopped(target, started, count + 1)
    end
  end

  defp produce(target, hour, count, spacing_ms) do
    started = System.monotonic_time(:microsecond)

    for i <- 1..count do
      assert {:ok, 1} = A.append(target, hour, 1)
      remaining = started + i * spacing_ms * 1000 - System.monotonic_time(:microsecond)
      if remaining > 0, do: Process.sleep(div(remaining, 1000))
    end

    %{
      events: count,
      elapsed_us: System.monotonic_time(:microsecond) - started,
      requested_spacing_ms: spacing_ms
    }
  end

  defp await(fun, deadline \\ System.monotonic_time(:millisecond) + 300_000) do
    unless fun.() do
      assert System.monotonic_time(:millisecond) < deadline,
             "Analysis recovery exceeded observation bound"

      Process.sleep(50)
      await(fun, deadline)
    end
  end

  defp storage do
    names =
      ~w(a0_analysis_events a0_analysis_progress a0_analysis_hours a0_analysis_checkpoints a0_analysis_archived_hours)

    Repo.one(
      from(c in "pg_class",
        prefix: "pg_catalog",
        where: c.relname in ^names and c.relnamespace == fragment("'public'::regnamespace"),
        select: fragment("sum(pg_total_relation_size(?))::bigint", c.oid)
      )
    )
  end
end
