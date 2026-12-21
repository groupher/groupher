Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/bulk-readback.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/state.exs",
  __DIR__
)

Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/cost.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../support/sql_case.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/core-architecture/paths.exs",
  __DIR__
)

defmodule InteractionA0.CoreArchitecture.BulkComparisonLoadTest do
  @moduledoc false
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt, PostReactionInfo}
  alias GroupherServer.Analysis.Model.ArticleParticipant
  alias GroupherServer.Observer.Logs.Model.Event
  alias GroupherServer.Performance.{SqlCapture, SqlCase}

  @endpoint InteractionA0.Diagnostics.Endpoint
  @variant Map.fetch!(
             %{
               "original" => :original,
               "identity" => :identity,
               "stats" => :stats,
               "combined" => :combined,
               "fact_fused" => :fact_fused
             },
             System.get_env("D12_VARIANT", "original")
           )
  @outer_checkout System.get_env("D12_OUTER_CHECKOUT", "1") == "1"
  @fixture_profile System.get_env("A0_FIXTURE", "command_warm")
  unless @fixture_profile in ["command_warm", "prior_state"], do: raise("invalid A0_FIXTURE")
  @group System.get_env("A0_GROUP", "g1")
  @groups %{"g0-dev" => :g0, "g0-sql" => :g0, "g1" => :g1, "g2" => :g2, "g3" => :g3, "g4" => :g4}
  @group_atom Map.fetch!(@groups, @group)

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)

    if @group_atom == :g0 do
      start_supervised!(
        {Oban,
         repo: Repo, queues: [cms_outbox: 5, member_preview: 3], plugins: [], testing: :disabled}
      )

      start_supervised!(CMS.Outbox.Dispatcher)
    else
      start_supervised!(
        {Oban,
         name: :a0_boundary_oban,
         repo: InteractionA0.BackgroundRepo,
         prefix: InteractionA0.Runtime.jobs_prefix(),
         queues: [a0_boundary_dispatch: 1, a0_boundary_stats: 2, a0_boundary_preview: 1],
         plugins: [],
         testing: :disabled}
      )

      if @group_atom in [:g3, :g4],
        do: start_supervised!({InteractionA0.BackgroundScanner, group: @group_atom, poll_ms: 50})
    end

    :ok
  end

  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @test_timeout_ms String.to_integer(System.get_env("INTERACTION_LOAD_TEST_TIMEOUT_MS", "180000"))
  @moduletag timeout: @test_timeout_ms

  @concurrency String.to_integer(System.get_env("INTERACTION_LOAD_CONCURRENCY", "4"))
  @requests String.to_integer(System.get_env("INTERACTION_LOAD_REQUESTS", "8"))
  @window_ms String.to_integer(System.get_env("INTERACTION_LOAD_WINDOW_MS", "3000"))
  @warmup_requests String.to_integer(System.get_env("INTERACTION_LOAD_WARMUP_REQUESTS", "0"))
  @distributed_targets String.to_integer(
                         System.get_env("INTERACTION_LOAD_DISTRIBUTED_TARGETS", "64")
                       )
  @request_timeout_ms String.to_integer(
                        System.get_env("INTERACTION_LOAD_REQUEST_TIMEOUT_MS", "60000")
                      )
  @background_drain_ms String.to_integer(System.get_env("A0_BACKGROUND_DRAIN_MS", "60000"))
  if System.get_env("INTERACTION_LOAD_FORMAL") == "1" and @background_drain_ms != 60_000,
    do: raise("formal background observation must remain 60000 ms")

  @available_modes [
    :hotspot,
    :distributed,
    :hot_read,
    :withdrawal,
    :duplicate,
    :replay,
    :cold_contention
  ]
  @requested_modes System.get_env("INTERACTION_LOAD_CASES", "") |> String.split(",", trim: true)
  if Enum.any?(@requested_modes, fn mode ->
       mode not in Enum.map(@available_modes, &Atom.to_string/1)
     end) do
    raise "Unknown INTERACTION_LOAD_CASES"
  end

  for mode <-
        Enum.filter(@available_modes, fn mode ->
          @requested_modes == [] or Atom.to_string(mode) in @requested_modes
        end) do
    @tag load_mode: mode
    test "#{mode} GraphQL vote window" do
      run_window(unquote(mode))
    end
  end

  defp run_window(mode) do
    supervisor = start_supervised!(Task.Supervisor)
    {warmup, fixtures} = fixture_connection(fn -> prepared_fixtures(mode) end)
    {:ok, :verified} = InteractionA0.Diagnostics.BulkReadback.verify_initial!(warmup ++ fixtures)
    probe = if mode == :hot_read, do: fixture_connection(fn -> prepare_probe(hd(fixtures)) end)
    if probe, do: probe_once(probe)
    warmup(supervisor, warmup, mode)
    InteractionA0.Diagnostics.BulkReadback.clear()
    targets = Enum.map(warmup ++ fixtures, & &1.article_id) |> Enum.uniq()

    # G2 的预热来源也必须先结清，不能计入测量后的停写追平。
    if @group_atom == :g2,
      do: drain_g2(warmup |> Enum.map(& &1.article_id) |> Enum.uniq())

    if @group_atom in [:g0, :g3, :g4],
      do: await_owned_background(targets, System.monotonic_time(:millisecond) + 60_000)

    if @group_atom in [:g0, :g3, :g4],
      do: await_jobs(System.monotonic_time(:millisecond) + 30_000)

    d12_state_before = InteractionA0.Diagnostics.State.snapshot()
    initial_backlog = owned_backlog(targets)
    initial_publications = if @group_atom == :g4, do: publication_counts(targets)
    jobs_before = worker_snapshot()
    cost_session = InteractionA0.Cost.start()
    on_exit(fn -> InteractionA0.Cost.cancel(cost_session) end)
    wall_started = DateTime.utc_now()
    started = System.monotonic_time(:microsecond)
    deadline = started + @window_ms * 1_000

    probe_task =
      if probe,
        do: Task.Supervisor.async_nolink(supervisor, fn -> probe_loop(probe, deadline, []) end)

    File.write!(System.fetch_env!("INTERACTION_LOAD_REPORT") <> ".started",
      DateTime.to_iso8601(wall_started))
    attempts = collect_attempts(supervisor, fixtures, deadline)
    drained = System.monotonic_time(:microsecond)
    d12_state_after = InteractionA0.Diagnostics.State.snapshot()
    probes = if probe_task, do: Task.await(probe_task, 60_000), else: []
    # Keep raw execution evidence even if independent reconciliation fails.
    write_report(System.fetch_env!("INTERACTION_LOAD_REPORT") <> ".attempts.ndjson", %{
      mode: mode,
      window_start_utc: wall_started,
      attempts: attempts
    })

    end_backlog = owned_backlog(targets)
    background_started = System.monotonic_time(:microsecond)
    InteractionA0.Cost.phase(cost_session, :post_input_background_drain)

    background_result =
      if @group_atom in [:g0, :g3, :g4] do
        capture_validation(fn ->
          await_owned_background(
            targets,
            System.monotonic_time(:millisecond) + @background_drain_ms
          )
        end)
      end

    # G2 前台只写事件；这里启动受控的停写后最小消费，不能冒称窗口内后台。
    if @group_atom == :g2, do: drain_g2(targets)

    background_observed_us =
      if @group_atom == :g1,
        do: nil,
        else: System.monotonic_time(:microsecond) - background_started

    background_drain_us =
      if @group_atom == :g2 or (background_result && background_result.status == "passed"),
        do: background_observed_us

    final_backlog = owned_backlog(targets)

    jobs_result =
      if @group_atom in [:g0, :g3, :g4] and background_result.status == "passed",
        do: capture_validation(fn -> await_jobs(System.monotonic_time(:millisecond) + 30_000) end)

    costs = InteractionA0.Cost.finish(cost_session)
    jobs_after = worker_snapshot()

    if costs do
      assert Enum.any?(costs.sql, &(&1.repo == "GroupherServer.Repo"))
      assert Enum.any?(costs.sql, &(is_integer(&1.modified_rows) and &1.modified_rows > 0))

      if @group_atom in [:g2, :g3, :g4],
        do: assert(Enum.any?(costs.sql, &(&1.repo == "InteractionA0.BackgroundRepo")))
    end

    stats_result = final_stats(targets)

    {:ok, :cached} = InteractionA0.Diagnostics.BulkReadback.cache_final!(fixtures)

    if System.get_env("D12_VERIFY_BULK") == "1" do
      verify_legacy_readback!(fixtures)
    end

    attempts =
      fixture_connection(fn ->
        Enum.zip(fixtures, attempts)
        |> Enum.map(fn {fixture, attempt} ->
          try do
            reconcile(attempt, fixture)
          rescue
            error ->
              Map.merge(attempt, %{
                reconciliation_error: inspect(error.__struct__),
                actual_change: nil
              })
          catch
            kind, _ ->
              Map.merge(attempt, %{reconciliation_error: Atom.to_string(kind), actual_change: nil})
          end
        end)
      end)

    native_events = verify_native_events(attempts)
    native_preview = if @group_atom == :g0, do: verify_native_preview(targets)
    async_evidence = if @group_atom == :g4, do: verify_async_events(attempts, targets, wall_started)
    admitted = Enum.filter(attempts, &is_integer(&1.started_us))
    sent = Enum.filter(admitted, &is_integer(&1.request_started_us))
    completed = Enum.filter(sent, &(is_integer(&1.finished_us) and &1.finished_us < deadline))
    successful = Enum.filter(completed, &successful?/1)
    changed = Enum.filter(completed, &confirmed_in_window?/1)
    changed_total = Enum.count(admitted, &(&1.actual_change == 1))
    terminal = Enum.filter(sent, &is_integer(&1.finished_us))
    last_completion = terminal |> Enum.map(& &1.finished_us) |> Enum.max(fn -> nil end)
    drain_ms = if last_completion, do: max(1, last_completion - started) / 1_000
    started_count = length(sent)

    report = %{
      mode: mode,
      experiment_group: @group,
      d12_variant: @variant,
      d12_state_before: d12_state_before,
      d12_state_after: d12_state_after,
      d12_outer_checkout: @outer_checkout,
      d12_checkout_metric_scope:
        if(@outer_checkout,
          do: "admission to outer checkout callback, includes bookkeeping",
          else: "bookkeeping before dispatch, not pool wait"
        ),
      d12_readback: "bulk_snapshot_v2_outside_input_window",
      fixture_profile: @fixture_profile,
      aggregate_cost: costs,
      runtime_profile: "p3-ordinary-pools-consumer-progress",
      load_profile: "d12-v2-bulk-readback-same-input-fixture",
      job_schema: if(@group_atom == :g0, do: "public", else: InteractionA0.Runtime.jobs_prefix()),
      native_event_acknowledgements: native_events,
      native_preview: native_preview,
      async_evidence: async_evidence,
      initial_publications: initial_publications,
      workers_before: jobs_before,
      workers_after: jobs_after,
      ordinary_read_probes: probes,
      ordinary_read_rate_hz: if(mode == :hot_read, do: 5, else: nil),
      initial_backlog: initial_backlog,
      end_backlog: end_backlog,
      final_backlog: final_backlog,
      background_validation: background_result,
      jobs_validation: jobs_result,
      stats_validation: stats_result,
      background_observation_limit_ms: @background_drain_ms,
      domain_failure_count_delta: consumer_failure_delta(initial_backlog, final_backlog),
      background_drain_us: background_drain_us,
      background_observed_us: background_observed_us,
      background_mode:
        if(@group_atom in [:g0, :g3, :g4],
          do: "continuous",
          else: if(@group_atom == :g2, do: "paused_then_controlled_drain", else: "not_started")
        ),
      load_mode: if(sustained?(), do: "sustained", else: "finite_burst"),
      warmup_requests: length(warmup),
      distinct_article_targets: fixtures |> Enum.map(& &1.article_id) |> Enum.uniq() |> length(),
      sent_distinct_article_targets:
        sent
        |> Enum.map(&Map.get(&1, :article_id))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> length(),
      window_ms: @window_ms,
      window_start_utc: wall_started,
      window_start_us: started,
      window_end_us: deadline,
      drain_ms: drain_ms,
      harness_drain_ms: max(1, drained - started) / 1_000,
      pool_exhausted_before_deadline: length(completed) == @requests,
      requested_count: @requests,
      not_started_count: @requests - started_count,
      not_started_after_checkout_count:
        Enum.count(admitted, &(&1.attempt_status == "not_started_after_checkout")),
      admitted_count: length(admitted),
      started_count: started_count,
      completed_count: length(completed),
      successful_count: length(successful),
      failed_count: length(completed) - length(successful),
      client_timeout_count: Enum.count(admitted, &(&1.attempt_status == "timeout")),
      in_flight: started_count - length(completed),
      completed_after_window:
        Enum.count(sent, &(is_integer(&1.finished_us) and &1.finished_us >= deadline)),
      confirmed_changed_in_window: length(changed),
      time_unknown: changed_total - length(changed),
      unresolved_count: Enum.count(admitted, &is_nil(&1.actual_change)),
      client_exit_count: Enum.count(admitted, &(&1.attempt_status == "exit")),
      outcome_matrix:
        Enum.frequencies_by(sent, fn attempt ->
          [
            Map.get(attempt, :execution_path, "unknown"),
            Map.get(attempt, :outcome) || "unknown",
            if(is_nil(attempt.actual_change), do: "unknown", else: attempt.actual_change)
          ]
          |> Enum.map_join("/", &to_string/1)
        end),
      requests_per_second: length(completed) * 1_000 / @window_ms,
      successful_requests_per_second: length(successful) * 1_000 / @window_ms,
      changes_per_second: length(changed) * 1_000 / @window_ms,
      drain_requests_per_second: if(drain_ms, do: length(terminal) * 1_000 / drain_ms),
      drain_successful_per_second:
        if(drain_ms, do: Enum.count(sent, &successful?/1) * 1_000 / drain_ms),
      concurrency: @concurrency,
      diagnostic: System.get_env("INTERACTION_LOAD_DIAGNOSTIC") == "1",
      attempts: attempts
    }

    report =
      Map.put(
        report,
        :foreground_validation,
        capture_validation(fn -> validate_foreground(report, attempts, mode) end)
      )

    write_report(System.fetch_env!("INTERACTION_LOAD_REPORT"), report)

    assert report.foreground_validation.status == "passed",
           "foreground validation failed; report retained"

    # 负面证据必须先完整落盘；这些断言不能吞掉前台已完成窗口。
    assert stats_result.status == "passed", "final Stats validation failed; report retained"

    if async_evidence do
      assert async_evidence.event_identity_valid, "event identities differ from confirmed changes"
      if background_result.status == "passed", do: assert(async_evidence.preview_valid)
    end

    if @group_atom == :g0 and background_result.status == "passed",
      do: assert(Enum.all?(native_preview, & &1.valid), "native preview differs from Fact")

    if @group_atom == :g0,
      do:
        assert(native_events.all_acknowledged, "native events remain unresolved; report retained")

    if background_result,
      do:
        assert(background_result.status == "passed", "background did not drain; report retained")

    if jobs_result,
      do: assert(jobs_result.status == "passed", "Oban jobs did not settle; report retained")
  end

  defp validate_foreground(report, attempts, mode) do
    assert Enum.sum(Map.values(report.outcome_matrix)) == report.started_count

    if System.get_env("INTERACTION_LOAD_FORMAL") == "1" do
      refute report.pool_exhausted_before_deadline,
             "fixture supply exhausted before the sustained window ended"
    end

    if @requests == 8 and @window_ms == 3_000 do
      assert report.started_count == @requests
      assert report.completed_count == @requests
    else
      assert report.started_count > 0
    end

    for attempt <- attempts do
      if is_integer(attempt.request_started_us) do
        assert_expected(attempt, mode)

        if report.diagnostic do
          assert attempt.sql.status == "collected",
                 "unattributed SQL in requested diagnostic window"
        end
      else
        assert attempt.actual_change == 0

        assert Map.take(attempt.final, [:participant, :voted]) ==
                 Map.take(attempt.initial, [:participant, :voted])
      end
    end
  end

  defp capture_validation(run) do
    run.()
    %{status: "passed"}
  rescue
    error in ExUnit.AssertionError -> %{status: "failed", error: inspect(error.__struct__)}
  end

  defp write_report(path, report) do
    File.write!(path, Jason.encode!(report) <> "\n", [:append])
  end

  defp prepared_fixtures(:hot_read), do: prepared_fixtures(:hotspot)

  defp prepared_fixtures(:cold_contention) when @warmup_requests > 0 do
    {fixtures(:cold_contention, @warmup_requests), fixtures(:cold_contention, @requests)}
  end

  defp prepared_fixtures(mode) do
    fixtures(mode, @requests + @warmup_requests) |> Enum.split(@warmup_requests)
  end

  defp warmup(supervisor, fixtures, :distributed = mode) do
    for fixture <- fixtures do
      [attempt] = collect_attempts(supervisor, [fixture], :infinity)
      {:ok, :cached} = InteractionA0.Diagnostics.BulkReadback.cache_final!([fixture])
      fixture_connection(fn -> assert_expected(reconcile(attempt, fixture), mode) end)
      settle_preparation_target(fixture.article_id, "warmup")
    end
  end

  defp warmup(supervisor, fixtures, mode) do
    attempts = collect_attempts(supervisor, fixtures, :infinity)
    {:ok, :cached} = InteractionA0.Diagnostics.BulkReadback.cache_final!(fixtures)

    fixture_connection(fn ->
      attempts
      |> Enum.zip(fixtures)
      |> Enum.each(fn {attempt, fixture} ->
        assert_expected(reconcile(attempt, fixture), mode)
      end)
    end)
  end

  defp settle_preparation_target(target, phase) do
    record_preparation(target, phase, "started", nil)

    try do
      case @group_atom do
        :g1 -> :ok
        :g2 -> drain_g2([target])
        _ -> await_owned_background([target], System.monotonic_time(:millisecond) + 60_000)
      end

      record_preparation(target, phase, "settled", owned_backlog([target]))
    rescue
      error ->
        backlog =
          try do
            owned_backlog([target])
          rescue
            _ -> nil
          end

        record_preparation(target, phase, "failed", backlog)
        reraise error, __STACKTRACE__
    end
  end

  defp record_preparation(target, phase, status, backlog) do
    File.write!(
      System.fetch_env!("INTERACTION_LOAD_REPORT") <> ".preparation.ndjson",
      Jason.encode!(%{
        group: @group,
        load_profile: "d12-v2-bulk-readback-same-input-fixture",
        phase: phase,
        target: target,
        status: status,
        at: DateTime.utc_now(),
        backlog: backlog
      }) <> "\n",
      [:append]
    )
  end

  # Long-lived fixture preparation and independent reconciliation own no connection during the measured window.
  defp fixture_connection(run), do: Repo.checkout(run, timeout: @test_timeout_ms)

  defp request_checkout(run) do
    if @outer_checkout do
      Repo.checkout(run)
    else
      run.()
    end
  end

  defp collect_attempts(supervisor, fixtures, deadline) do
    started = :ets.new(:vote_load_attempts, [:public])

    try do
      outcomes =
        Task.Supervisor.async_stream_nolink(
          supervisor,
          fixtures,
          fn fixture ->
            admitted = System.monotonic_time(:microsecond)

            outcome =
              if deadline == :infinity or admitted < deadline do
                id = Ecto.UUID.generate()

                raw = %{
                  client_attempt_id: id,
                  command_id: fixture.command_id,
                  article_id: fixture.article_id,
                  started_us: admitted,
                  finished_us: nil,
                  request_started_us: nil,
                  request_id: nil,
                  status: nil,
                  errors: [],
                  data: nil,
                  attempt_status: "admitted"
                }

                :ets.insert(started, {fixture.command_id, raw})

                capture_attempt(fixture, id, fn ->
                  request_checkout(fn ->
                    checked_out = System.monotonic_time(:microsecond)
                    conn = request_conn(fixture, id)
                    request_started = System.monotonic_time(:microsecond)

                    if deadline == :infinity or request_started < deadline do
                      :ets.insert(
                        started,
                        {fixture.command_id,
                         Map.merge(raw, %{
                           request_started_us: request_started,
                           checkout_us: checked_out - admitted,
                           connection_setup_us: request_started - checked_out
                         })}
                      )

                      request(fixture, conn, id, admitted, checked_out, request_started)
                    else
                      Map.merge(raw, %{
                        attempt_status: "not_started_after_checkout",
                        checkout_us: checked_out - admitted,
                        connection_setup_us: request_started - checked_out
                      })
                    end
                  end)
                end)
              else
                nil
              end

            {fixture.command_id, outcome}
          end,
          max_concurrency: @concurrency,
          timeout: @request_timeout_ms,
          on_timeout: :kill_task,
          zip_input_on_exit: true,
          ordered: false
        )
        |> Map.new(fn
          {:ok, {id, nil}} ->
            {id, attempt_record(%{command_id: id}, {:ok, nil}, started)}

          {:ok, {id, attempt}} ->
            {id, attempt}

          {:exit, {fixture, reason}} ->
            {fixture.command_id, attempt_record(fixture, {:exit, reason}, started)}
        end)

      Enum.map(fixtures, &Map.fetch!(outcomes, &1.command_id))
    after
      :ets.delete(started)
    end
  end

  defp attempt_record(fixture, {:ok, nil}, _started) do
    %{
      command_id: fixture.command_id,
      request_id: nil,
      started_us: nil,
      request_started_us: nil,
      finished_us: nil,
      status: nil,
      data: nil,
      errors: [],
      attempt_status: "not_started"
    }
  end

  defp attempt_record(fixture, {:exit, reason}, started) do
    raw =
      case :ets.lookup(started, fixture.command_id) do
        [{_, attempt}] -> attempt
        [] -> attempt_record(fixture, {:ok, nil}, started)
      end

    Map.merge(raw, %{
      attempt_status: if(reason == :timeout, do: "timeout", else: "exit"),
      finished_us: System.monotonic_time(:microsecond),
      failure_kind: if(is_atom(reason), do: Atom.to_string(reason), else: "task_exit")
    })
  end

  defp fixtures(mode, count) do
    documents = Map.new(["UpvotePost", "UndoUpvotePost"], &{&1, SqlCase.document(&1)})
    owner = unique_user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)

    on_exit(fn ->
      fixture_connection(fn ->
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end)
    end)

    # For sustained reads, distribute independent user intents across a fixed, reportable Article set.
    targets =
      if mode == :distributed and (sustained?() or @fixture_profile == "prior_state") do
        number = if sustained?(), do: min(@distributed_targets, count), else: count

        for _ <- 1..number do
          {_, separate, _, _} = mock_article(:post, community, owner)
          separate
        end
      else
        []
      end

    templates =
      if @fixture_profile == "prior_state" and mode != :cold_contention do
        initializer = unique_user()

        for target <- if(targets == [], do: [article], else: targets), into: %{} do
          {:ok, template} = InteractionA0.PriorState.template(target, initializer)
          if mode == :distributed, do: settle_preparation_target(target.id, "identity_template")
          {target.id, template}
        end
      else
        %{}
      end

    Enum.map(1..count, fn index ->
      target =
        cond do
          targets != [] ->
            Enum.at(targets, rem(index - 1, length(targets)))

          mode == :distributed ->
            {_, separate, _, _} = mock_article(:post, community, owner)
            separate

          true ->
            article
        end

      user = unique_user()

      if template = templates[target.id],
        do: assert({:ok, 1} = InteractionA0.PriorState.seed_member(target, user, template))

      binding = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: community.id)
      path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
      command_id = Ecto.UUID.generate()

      fixture = %{
        article_id: target.id,
        community_id: community.id,
        user: user,
        documents: documents,
        path: path,
        command_id: command_id,
        operation: "UpvotePost",
        field: "upvotePost"
      }

      if @fixture_profile == "command_warm" and mode in [:replay, :duplicate, :withdrawal] do
        assert {:ok, _} = CMS.Interactions.upvote(target, user, Ecto.UUID.generate())
        assert {:ok, _} = CMS.Interactions.undo_upvote(target, user, Ecto.UUID.generate())
      end

      fixture =
        case {mode, sustained?()} do
          {stable, _} when stable in [:hotspot, :distributed] ->
            # Only fixture preparation uses domain commands. Every measured intent uses real GraphQL.
            if @fixture_profile == "command_warm" do
              assert {:ok, _} = CMS.Interactions.upvote(target, user, Ecto.UUID.generate())
              assert {:ok, _} = CMS.Interactions.undo_upvote(target, user, Ecto.UUID.generate())
            end

            fixture

          {:cold_contention, _} ->
            fixture

          {:replay, _} ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(fixture, Ecto.UUID.generate()).data

            fixture

          {:duplicate, _} ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate()).data

            fixture

          {:withdrawal, _} ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate()).data

            %{fixture | operation: "UndoUpvotePost", field: "undoUpvotePost"}

          _ ->
            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate()).data

            assert %{"reactionOutcome" => "CHANGED"} =
                     dispatch(
                       %{
                         fixture
                         | command_id: Ecto.UUID.generate(),
                           operation: "UndoUpvotePost",
                           field: "undoUpvotePost"
                       },
                       Ecto.UUID.generate()
                     ).data

            fixture
        end

      removal = mode in [:hotspot, :distributed] and
        rem(div(index - 1, max(1, length(targets))), 2) == 1
      if removal do
        prepared = dispatch(%{fixture | command_id: Ecto.UUID.generate()}, Ecto.UUID.generate())
        assert prepared.data["reactionOutcome"] == "CHANGED"
      end
      fixture = if removal, do: %{fixture | operation: "UndoUpvotePost", field: "undoUpvotePost"}, else: fixture
      initial = %{participant: true, projection: true, voted: removal}

      Map.merge(fixture, %{initial: initial, initial_receipt: nil})
    end)
  end

  defp sustained?, do: System.get_env("INTERACTION_LOAD_MODE") == "sustained"

  defp unique_user do
    key = Ecto.UUID.generate() |> String.replace("-", "") |> String.slice(0, 18)

    {:ok, user} =
      db_insert(:user, mock_attrs(:user, %{login: "v" <> key, email: key <> "@example.test"}))

    user
  end

  defp capture_attempt(fixture, id, run) do
    if System.get_env("INTERACTION_LOAD_DIAGNOSTIC") == "1" do
      {{:ok, result}, sample} = SqlCapture.capture(id, fixture.operation, fn -> {:ok, run.()} end)

      Map.put(result, :sql, %{
        status: sample.status,
        unattributed: sample.unattributed,
        scope:
          "request process and descendants, including checkout setup/release; no unsupported phase timestamps",
        metrics: SqlCapture.counts(sample.queries),
        fingerprints: SqlCapture.fingerprints(sample.queries),
        counter:
          Enum.filter(
            sample.queries,
            &(&1.source == "post_reaction_infos" and &1.verb in ["UPDATE", "INSERT"])
          ),
        commit: Enum.find(sample.queries, &(&1.verb == "COMMIT"))
      })
    else
      run.()
    end
  end

  defp request(fixture, conn, request_id, admitted, checked_out, started) do
    result = dispatch(fixture, conn)

    finished = System.monotonic_time(:microsecond)

    Map.merge(result, %{
      client_attempt_id: request_id,
      command_id: fixture.command_id,
      article_id: fixture.article_id,
      started_us: admitted,
      request_started_us: started,
      checkout_us: checked_out - admitted,
      connection_setup_us: started - checked_out,
      finished_us: finished,
      elapsed_us: finished - started,
      total_us: finished - admitted,
      attempt_status: "completed"
    })
  end

  defp request_conn(fixture, request_id) do
    simu_conn(:user, fixture.user)
    |> put_private(:a0_group, @group_atom)
    |> put_private(:d12_variant, @variant)
    |> put_req_header("x-request-id", request_id)
  end

  defp dispatch(fixture, request_id) when is_binary(request_id),
    do: dispatch(fixture, request_conn(fixture, request_id))

  defp dispatch(fixture, %Plug.Conn{} = conn) do
    conn =
      post(conn, "/graphql", %{
        query: Map.fetch!(fixture.documents, fixture.operation),
        operationName: fixture.operation,
        variables: %{article: fixture.path, commandId: fixture.command_id}
      })

    response = %{
      request_id: conn.assigns[:http_request_id],
      status: conn.status,
      response_bytes: byte_size(conn.resp_body)
    }

    case Jason.decode(conn.resp_body) do
      {:ok, body} when is_map(body) ->
        data = if is_map(body["data"]), do: Map.get(body["data"], fixture.field)
        errors = body["errors"] || []

        Map.merge(response, %{
          data: if(is_map(data), do: Map.take(data, ["commandId", "reactionOutcome", "interactionState", "articleStats"])),
          errors:
            if(is_list(errors),
              do: errors,
              else: [%{"transport_error" => "invalid_graphql_errors"}]
            )
        })

      _ ->
        Map.merge(response, %{
          data: nil,
          errors: [%{"transport_error" => "invalid_graphql_response"}]
        })
    end
  end

  defp legacy_receipt_evidence(fixture) do
    case Repo.get_by(CommandReceipt,
           initiator_type: "user",
           initiator_key: to_string(fixture.user.id),
           command_id: fixture.command_id
         ) do
      nil ->
        nil

      receipt ->
        %{
          initiator_type: receipt.initiator_type,
          initiator_key: receipt.initiator_key,
          operation_ref: receipt.operation_ref,
          outcome: confirmation_outcome(receipt.confirmation)
        }
    end
  end

  defp confirmation_outcome(%{"data" => %{"outcome" => outcome}}) when is_binary(outcome),
    do: String.upcase(outcome)

  defp confirmation_outcome(_), do: nil

  defp reconcile(attempt, fixture) do
    receipt = InteractionA0.Diagnostics.BulkReadback.receipt(fixture)

    events = InteractionA0.Diagnostics.BulkReadback.events(fixture)

    matched =
      Enum.filter(
        events,
        &(not is_nil(attempt.request_id) and &1.http_request_id == attempt.request_id)
      )

    event =
      case matched do
        [event] -> event
        _ -> nil
      end

    final = InteractionA0.Diagnostics.BulkReadback.state(fixture)
    outcome = if receipt, do: receipt.outcome
    changed = final.voted != fixture.initial.voted
    actual_change = classify_change(fixture.initial_receipt, receipt, changed, attempt, event)
    execution_path = if event, do: event.event, else: "unknown"

    Map.merge(attempt, %{
      initiator_type: "user",
      initiator_key: to_string(fixture.user.id),
      article_id: fixture.article_id,
      initial_receipt: fixture.initial_receipt,
      receipt: receipt,
      operation_ref: if(receipt, do: receipt.operation_ref),
      execution_path: execution_path,
      event_count: length(matched),
      command_events: events,
      outcome: outcome,
      actual_change: actual_change,
      initial: fixture.initial,
      final: final
    })
  end

  defp classify_change(initial_receipt, receipt, changed, attempt, event) do
    cond do
      initial_receipt && receipt == initial_receipt && not changed ->
        0

      receipt && receipt.outcome == "CHANGED" && is_nil(initial_receipt) && changed ->
        1

      receipt && receipt.outcome == "UNCHANGED" && is_nil(initial_receipt) && not changed ->
        0

      is_nil(receipt) && not changed &&
          attempt.attempt_status in ["not_started", "not_started_after_checkout"] ->
        0

      is_nil(receipt) && not changed && event && event.event == "command.rolled_back" ->
        0

      true ->
        nil
    end
  end

  defp successful?(attempt),
    do: attempt.status == 200 and attempt.errors == [] and is_map(attempt.data)

  defp confirmed_in_window?(attempt) do
    attempt.actual_change == 1 and
      (attempt.execution_path == "command.committed" or successful?(attempt))
  end

  defp assert_expected(attempt, mode) do
    {path, outcome, change} =
      case mode do
        :replay -> {"command.recovered", "CHANGED", 0}
        :duplicate -> {"command.committed", "UNCHANGED", 0}
        _ -> {"command.committed", "CHANGED", 1}
      end

    assert successful?(attempt)
    assert attempt.receipt && attempt.receipt.outcome == outcome
    assert attempt.event_count == 1
    assert attempt.execution_path == path

    assert Enum.any?(
             attempt.command_events,
             &(&1.http_request_id == attempt.request_id and
                 &1.operation_ref == attempt.operation_ref)
           )

    assert attempt.data["commandId"] == attempt.command_id
    assert attempt.data["reactionOutcome"] == outcome
    assert attempt.actual_change == change
    assert attempt.final.voted == (not attempt.initial.voted)
    assert attempt.data["interactionState"]["viewerHasUpvoted"] == attempt.final.voted
  end

  @ordinary_query "query A0OrdinaryRead($community: String!, $thread: Thread!, $innerIds: [ID!]!) { articleStats(community: $community, thread: $thread, innerIds: $innerIds) { community thread innerId upvotesCount commentsCount } }"

  defp prepare_probe(fixture) do
    community = Repo.get_by!(CMS.Model.Community, slug: fixture.path.community)
    {_, article, _, _} = mock_article(:post, community, fixture.user)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    %{
      actor: fixture.user,
      variables: %{
        community: community.slug,
        thread: "POST",
        innerIds: [to_string(binding.inner_id)]
      }
    }
  end

  defp probe_once(probe) do
    started = System.monotonic_time(:microsecond)

    result =
      Repo.checkout(fn ->
        checked_out = System.monotonic_time(:microsecond)

        conn =
          simu_conn(:user, probe.actor)
          |> put_private(:a0_group, @group_atom)
          |> put_private(:d12_variant, @variant)
          |> put_req_header("x-request-id", Ecto.UUID.generate())

        response =
          post(conn, "/graphql", %{
            query: @ordinary_query,
            operationName: "A0OrdinaryRead",
            variables: probe.variables
          })
          |> json_response(200)

        assert response["errors"] in [nil, []], inspect(response)
        assert [row] = response["data"]["articleStats"]
        assert row["community"] == probe.variables.community
        assert row["innerId"] == hd(probe.variables.innerIds)
        assert row["upvotesCount"] == 0
        %{checkout_us: checked_out - started}
      end)

    Map.merge(result, %{total_us: System.monotonic_time(:microsecond) - started, correct: true})
  end

  defp probe_loop(probe, deadline, rows) do
    if System.monotonic_time(:microsecond) < deadline do
      tick = System.monotonic_time(:microsecond)
      row = probe_once(probe)
      remaining = max(0, min(deadline, tick + 200_000) - System.monotonic_time(:microsecond))

      receive do
      after
        div(remaining, 1000) -> :ok
      end

      probe_loop(probe, deadline, [row | rows])
    else
      Enum.reverse(rows)
    end
  end

  defp worker_snapshot do
    if @group_atom == :g0 do
      Repo.all(from(j in Oban.Job, where: j.queue in ["cms_outbox", "member_preview"],
        group_by: [j.queue, j.state], select: %{queue: j.queue, state: j.state,
          jobs: count(j.id), attempts: sum(j.attempt),
          retries: sum(fragment("greatest(? - 1, 0)", j.attempt))}))
    else
      InteractionA0.BackgroundRepo.all(from(j in Oban.Job,
        where: j.queue in ["a0_boundary_dispatch", "a0_boundary_stats", "a0_boundary_preview"],
        group_by: [j.queue, j.state], select: %{queue: j.queue, state: j.state,
          jobs: count(j.id), attempts: sum(j.attempt),
          retries: sum(fragment("greatest(? - 1, 0)", j.attempt))}),
        prefix: InteractionA0.Runtime.jobs_prefix())
    end
  end

  defp await_jobs(deadline) do
    pending =
      InteractionA0.Cost.probe(fn ->
        if @group_atom == :g0 do
          Repo.exists?(
            from(j in Oban.Job,
              where:
                j.queue in ["cms_outbox", "member_preview"] and
                  j.state in ["available", "scheduled", "executing", "retryable"]
            )
          )
        else
          InteractionA0.BackgroundRepo.exists?(
            from(j in Oban.Job,
              where:
                j.queue in ["a0_boundary_dispatch", "a0_boundary_stats", "a0_boundary_preview"] and
                  j.state in ["available", "scheduled", "executing", "retryable"] and
                  fragment("?->>'group'", j.args) == ^@group
            ),
            prefix: InteractionA0.Runtime.jobs_prefix()
          )
        end
      end)

    if pending do
      assert System.monotonic_time(:millisecond) < deadline, "Oban acknowledgement did not settle"

      receive do
      after
        25 -> :ok
      end

      await_jobs(deadline)
    end
  end

  defp final_stats(targets) do
    if @group_atom == :g1 do
      %{status: "passed", applicable: false, targets: []}
    else
      observations =
        fixture_connection(fn ->
          for target <- targets do
            expected =
              Repo.all(from(f in ArticleUpvote, where: f.article_id == ^target, select: f.user_id, order_by: f.user_id))

            observed =
              if @group_atom == :g0 do
                Repo.one(
                  from(s in PostReactionInfo,
                    where: s.article_id == ^target,
                    select: %{
                      count: s.upvotes_count,
                      cardinality: fragment("rb64_cardinality(?)", s.upvoted_user_ids),
                      members: fragment("rb64_to_array(?)", s.upvoted_user_ids)
                    }
                  )
                )
              else
                InteractionA0.BackgroundRepo.one(
                  from(s in "a0_boundary_stats",
                    where: s.article_id == type(^target, Ecto.UUID),
                    select: %{
                      count: s.count,
                      cardinality: fragment("rb64_cardinality(?)", s.user_ids),
                      members: fragment("rb64_to_array(?)", s.user_ids)
                    }
                  )
                )
              end

            %{
              target: target,
              expected: length(expected),
              observed: if(observed, do: Map.drop(observed, [:members])),
              consistent: observed == %{count: length(expected), cardinality: length(expected), members: expected}
            }
          end
        end)

      %{
        status: if(Enum.all?(observations, & &1.consistent), do: "passed", else: "failed"),
        applicable: true,
        targets: observations
      }
    end
  end

  defp verify_async_events(attempts, targets, wall_started) do
    expected = attempts
      |> Enum.filter(&(&1.actual_change == 1))
      |> Map.new(fn a ->
        {a.operation_ref, {a.article_id, String.to_integer(a.initiator_key),
          if(a.final.voted, do: "add", else: "remove")}}
      end)

    ids = Enum.map(targets, &Ecto.UUID.dump!/1)
    rows = Repo.all(from(e in "a0_boundary_events",
      where: e.article_id in ^ids and e.occurred_at >= ^wall_started,
      select: {e.operation_ref, e.article_id, e.actor_id, e.action, e.dispatched}))
    actual = Map.new(rows, fn {ref, article, actor, action, _} ->
      {Ecto.UUID.load!(ref), {Ecto.UUID.load!(article), actor, action}}
    end)
    previews = for target <- targets do
      key = struct!(CMS.Interactions.Model.MemberPreviewBatch, article_id: target, type: :upvote)
      {:ok, expected_members} = CMS.Interactions.MemberPreviews.Projection.members(key)
      expected_ids = Enum.map(expected_members, & &1.user_id)
      observed = Repo.one(from(p in "a0_boundary_previews",
        where: p.article_id == type(^target, Ecto.UUID), select: p.members))
      observed_ids = Enum.map(observed || [], & &1["user_id"])
      %{target: target, expected: expected_ids, observed: observed_ids, valid: expected_ids == observed_ids}
    end
    %{event_identity_valid: expected == actual and map_size(expected) == length(rows),
      events: length(rows), dispatched: Enum.count(rows, &elem(&1, 4)),
      preview_valid: Enum.all?(previews, & &1.valid), previews: previews,
      publications: publication_counts(targets)}
  end

  defp verify_native_preview(targets) do
    {:ok, previews} = CMS.Interactions.Projection.Query.article_upvote_previews(:post, targets)
    for target <- targets do
      key = struct!(CMS.Interactions.Model.MemberPreviewBatch, article_id: target, type: :upvote)
      {:ok, expected} = CMS.Interactions.MemberPreviews.Projection.members(key)
      observed = previews[target].latest_upvoted_users
      %{target: target, expected: Enum.map(expected, & &1.user_id), observed: Enum.map(observed, & &1.user_id),
        valid: Enum.map(expected, & &1.user_id) == Enum.map(observed, & &1.user_id)}
    end
  end

  defp publication_counts(targets) do
    ids = Enum.map(targets, &Ecto.UUID.dump!/1)
    %{stats: Repo.aggregate(from(e in "a0_boundary_publication_events", where: e.article_id in ^ids), :count),
      preview: Repo.aggregate(from(e in "a0_boundary_preview_publication_events", where: e.article_id in ^ids), :count)}
  end

  defp verify_native_events(attempts) do
    if @group_atom == :g0 do
      changed = Enum.filter(attempts, &(&1.actual_change == 1))
      commands = Enum.map(changed, & &1.command_id)

      refs =
        Repo.all(
          from(r in CommandReceipt, where: r.command_id in ^commands, select: r.operation_ref)
        )

      statuses =
        Repo.all(
          from(e in CMS.Outbox.Event,
            where:
              e.operation_ref in ^refs and
                e.event in ["interaction.post_upvote_added", "interaction.post_upvote_removed"],
            select: e.status
          )
        )

      %{
        changed_commands: length(changed),
        confirmed_events: length(statuses),
        statuses: Enum.frequencies(statuses),
        all_acknowledged:
          length(statuses) == length(changed) and Enum.all?(statuses, &(&1 == :done))
      }
    end
  end

  defp owned_backlog(targets), do: InteractionA0.Cost.probe(fn -> owned_backlog_raw(targets) end)

  defp owned_backlog_raw(targets) do
    if @group_atom == :g0 do
      events =
        Repo.aggregate(
          from(e in CMS.Outbox.Event,
            where:
              e.resource_id in ^targets and e.status != :done and
                e.event in ["interaction.post_upvote_added", "interaction.post_upvote_removed"]
          ),
          :count
        )

      previews =
        Repo.aggregate(
          from(p in CMS.Interactions.Model.MemberPreviewBatch, where: p.article_id in ^targets),
          :count
        )

      %{source_events: events, preview_targets: previews, pending_units: events + previews}
    else
      if @group_atom == :g1 do
        nil
      else
        ids = Enum.map(targets, &Ecto.UUID.dump!/1)

        if @group_atom == :g4 do
          source =
            InteractionA0.BackgroundRepo.aggregate(
              from(e in "a0_boundary_events",
                where:
                  e.article_id in ^ids and e.experiment_group == "g4" and e.dispatched == false
              ),
              :count
            )

          todos =
            InteractionA0.BackgroundRepo.aggregate(
              from(t in "a0_boundary_todos", where: t.article_id in ^ids and t.done == false),
              :count
            )

          previews =
            InteractionA0.BackgroundRepo.aggregate(
              from(p in "a0_boundary_previews",
                where: p.article_id in ^ids and p.requested > p.applied
              ),
              :count
            )

          oldest = InteractionA0.BackgroundRepo.one(from(e in "a0_boundary_events",
            where: e.article_id in ^ids and not e.dispatched,
            select: type(min(e.occurred_at), :utc_datetime_usec)))
          oldest_stats = InteractionA0.BackgroundRepo.one(from(t in "a0_boundary_todos",
            join: e in "a0_boundary_events", on: e.id == t.event_id,
            where: t.article_id in ^ids and not t.done, select: type(min(e.occurred_at), :utc_datetime_usec)))
          oldest_preview = InteractionA0.BackgroundRepo.one(from(p in "a0_boundary_previews",
            where: p.article_id in ^ids and p.requested > p.applied, select: type(min(p.oldest_at), :utc_datetime_usec)))
          %{
            oldest_dispatch_at: oldest,
            oldest_stats_at: oldest_stats,
            oldest_preview_at: oldest_preview,
            sampled_at: DateTime.utc_now(),
            source_events: source,
            consumer_progress: InteractionA0.ConsumerProgress.metrics(targets),
            stats_todos: todos,
            preview_targets: previews,
            pending_units: source + todos + previews
          }
        else
          events =
            InteractionA0.BackgroundRepo.aggregate(
              from(e in "a0_boundary_events",
                where:
                  e.article_id in ^ids and e.experiment_group == ^@group and
                    e.stats_applied == false
              ),
              :count
            )

          %{
            source_events: events,
            pending_units: events,
            consumer_progress:
              if(@group_atom == :g3, do: InteractionA0.ConsumerProgress.metrics(targets))
          }
        end
      end
    end
  end

  defp consumer_failure_delta(initial, final) do
    case {get_in(initial || %{}, [:consumer_progress, :failure_count]),
          get_in(final || %{}, [:consumer_progress, :failure_count])} do
      {first, last} when is_integer(first) and is_integer(last) -> last - first
      _ -> nil
    end
  end

  defp await_owned_background(targets, deadline) do
    if owned_backlog(targets).pending_units > 0 do
      assert System.monotonic_time(:millisecond) < deadline,
             "background did not automatically drain"

      receive do
      after
        25 -> :ok
      end

      await_owned_background(targets, deadline)
    end
  end

  defp drain_g2(targets) do
    for target <- targets do
      drain_g2_target(target)
    end
  end

  defp drain_g2_target(target) do
    {:ok, n} = InteractionA0.Background.publish(:g2, target, 500)
    if n > 0, do: drain_g2_target(target)
  end

  defp verify_legacy_readback!(fixtures) do
    for f <- fixtures do
      assert initial_state(f) == InteractionA0.Diagnostics.BulkReadback.state(f)
      assert legacy_receipt_evidence(f) == InteractionA0.Diagnostics.BulkReadback.receipt(f)

      events =
        Repo.all(
          from(e in Event,
            where:
              e.community_id == ^f.community_id and e.initiator_type == "user" and
                e.initiator_key == ^to_string(f.user.id) and e.command_id == ^f.command_id,
            select: %{
              http_request_id: e.http_request_id,
              event: e.event,
              operation_ref: e.operation_ref,
              outcome: e.outcome
            }
          )
        )

      assert Enum.sort(events) == Enum.sort(InteractionA0.Diagnostics.BulkReadback.events(f))
    end
  end

  defp initial_state(fixture) do
    %{article_id: id, user: user} = fixture

    %{
      participant:
        Repo.exists?(
          from(p in ArticleParticipant, where: p.article_id == ^id and p.user_id == ^user.id)
        ),
      projection: Repo.exists?(from(p in PostReactionInfo, where: p.article_id == ^id)),
      voted:
        Repo.exists?(
          from(v in ArticleUpvote, where: v.article_id == ^id and v.user_id == ^user.id)
        )
    }
  end
end
