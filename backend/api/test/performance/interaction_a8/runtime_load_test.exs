Code.require_file("../support/s1_revision.exs", __DIR__)
Code.require_file("../support/s2_revision.exs", __DIR__)

defmodule GroupherServer.Test.Performance.InteractionA8.RuntimeLoadTest do
  @moduledoc "正式互动运行链路的有界共同负载，使用当前 worktree 独立 dev 数据库。"
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{Accounts, Analysis, CMS, Repo}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    Publication,
    ReactionStats
  }

  alias CMS.Model.{Article, ArticleBinding, ArticleUpvote, CommandReceipt, Community}
  alias Accounts.Model.User
  alias CMS.Outbox.InteractionDispatcher

  @endpoint GroupherServerWeb.Endpoint
  @moduletag :performance
  @moduletag timeout: 4_500_000
  @moduletag skip: System.get_env("INTERACTION_A8") != "1"
  @foreground GroupherServer.InteractionA8Repo

  @private """
  query State($paths: [ArticlePathInput!]!) {
    articleInteractionStates(paths: $paths) {
      interactionRevision viewerHasUpvoted publishedUpvotesCount publishedViewerHasUpvoted
    }
  }
  """

  @tag timeout: 5_000
  test "固定输入 lane 不等待超出测量窗口的时隙" do
    now = System.monotonic_time(:millisecond)
    started = now - 29_000
    deadline = started + 30_000

    assert :stop = await_input_slot({started, 1, 24, 53}, deadline)
    assert :stop = await_input_slot({started, 1, 24, 30}, deadline)
    assert nil == await_input_slot(nil, deadline)
  end

  test "资源及待办观测通过真实 SQL 独立读取" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    counters = :counters.new(8, [])
    roles = :ets.new(:interaction_a8_smoke, [:set])

    try do
      snapshot = resource_snapshot({counters, roles})
      assert is_integer(snapshot.database.commits)
      assert snapshot.storage_bytes > 0
      assert %{"source" => sources, "ticket_feedback" => tickets} = pending_roles()
      assert sources >= 0 and tickets >= 0

      send(self(), :stop)
      assert [%{waits: waits}] = recovery_wait_samples(System.monotonic_time(:millisecond), [])
      assert is_list(waits)
    after
      :ets.delete(roles)
      Ecto.Adapters.SQL.Sandbox.checkin(Repo)
    end
  end

  test "真实 GraphQL 共同负载、后台调度、停止写入后自动追平" do
    s2? = System.get_env("INTERACTION_S2") == "1"
    if s2?, do: assert(is_nil(System.get_env("INTERACTION_S1_REVISION")))

    revision =
      if System.get_env("INTERACTION_S1_REVISION"),
        do: GroupherServer.Performance.S1Revision.load!()

    root = Path.expand("../../../../..", __DIR__)

    s2_revision =
      if System.get_env("INTERACTION_S2_REVISION") do
        assert s2?
        GroupherServer.Performance.S2Revision.load!(root)
      end

    diagnostic_handler = {__MODULE__, :sql_metrics}
    counters = :counters.new(8, [:write_concurrency])
    diagnostic = System.get_env("INTERACTION_A8_DIAGNOSTIC") == "1"
    detailed_sql = diagnostic and System.get_env("INTERACTION_A8_DETAIL_SQL") == "1"
    role_series? = s2? and System.get_env("INTERACTION_S2_ROLE_SERIES") == "1"
    roles = :ets.new(:interaction_a8_roles, [:public, :set, write_concurrency: true])
    job_handler = {__MODULE__, :role_metrics}

    if diagnostic do
      :erlang.system_flag(:backtrace_depth, 25)

      :ok =
        :telemetry.attach_many(
          job_handler,
          [[:oban, :job, :start], [:oban, :job, :stop], [:oban, :job, :exception]],
          &__MODULE__.role_event/4,
          roles
        )
    end

    :ok =
      :telemetry.attach_many(
        diagnostic_handler,
        [
          [:groupher_server, :interaction_a8_foreground, :query],
          [:groupher_server, :interaction_a8_background, :query]
        ],
        fn [_app, pool, :query],
           measurements,
           metadata,
           {counters, diagnostic, roles, detailed_sql, s2?, role_series?} ->
          offset = if pool == :interaction_a8_foreground, do: 0, else: 4
          :counters.add(counters, offset + 1, 1)

          for {field, index} <- [query_time: 2, queue_time: 3, decode_time: 4] do
            :counters.add(
              counters,
              offset + index,
              System.convert_time_unit(Map.get(measurements, field, 0), :native, :microsecond)
            )
          end

          if diagnostic and pool == :interaction_a8_background do
            role = Process.get(:interaction_a8_role, "scheduler")

            increments = [
              {2, 1},
              {3, micros(measurements, :query_time)},
              {4, micros(measurements, :queue_time)}
            ]

            :ets.update_counter(roles, {role, :sql}, increments, {{role, :sql}, 0, 0, 0})

            if role_series? do
              record_claim_batch(roles, role, metadata, increments)
            end

            if role == "foreground_writer" do
              sample = "sample:#{:erlang.phash2(metadata.query)}"

              if :ets.insert_new(roles, {{role, sample}, 1, 0, 0}) do
                {:current_stacktrace, stack} = Process.info(self(), :current_stacktrace)

                trace =
                  Enum.map(stack, fn {mod, fun, arity, _} ->
                    {mod, fun, if(is_integer(arity), do: arity, else: length(arity))}
                  end)

                key =
                  "trace:#{String.slice(metadata.query, 0, 100)}:#{inspect(trace, limit: :infinity, printable_limit: :infinity)}"

                :ets.insert(roles, {{role, key}, 1, 0, 0})
              end
            end

            if role == "scheduler" or detailed_sql do
              source = Map.get(metadata, :source) || "none"
              operation = metadata.query |> String.split(" ", parts: 2) |> hd()
              metric = "sql:#{source}:#{operation}"
              :ets.update_counter(roles, {role, metric}, increments, {{role, metric}, 0, 0, 0})

              if s2? and detailed_sql do
                fingerprint = :crypto.hash(:sha256, metadata.query) |> Base.encode16(case: :lower)
                key = "fingerprint:#{source}:#{operation}:#{fingerprint}"
                :ets.update_counter(roles, {role, key}, increments, {{role, key}, 0, 0, 0})
              end

              if role == "scheduler" do
                owner = inspect(:proc_lib.initial_call(self()))
                owner_metric = "owner:#{owner}:#{source}:#{operation}"

                :ets.update_counter(
                  roles,
                  {role, owner_metric},
                  increments,
                  {{role, owner_metric}, 0, 0, 0}
                )
              end
            end
          end

          case metadata do
            %{result: {:error, %Postgrex.Error{postgres: postgres}}} ->
              IO.puts(
                "A8 SQL error #{inspect(Map.take(postgres, [:code, :detail, :message]))} query=#{metadata.query}"
              )

            _ ->
              :ok
          end
        end,
        {counters, diagnostic, roles, detailed_sql, s2?, role_series?}
      )

    :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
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

    background_pool = String.to_integer(System.get_env("INTERACTION_A8_BACKGROUND_POOL", "2"))
    assert background_pool in [2, 4] or (s2? and diagnostic and background_pool == 6)
    start_repo(@foreground, target, 12)
    start_repo(GroupherServer.InteractionRepo, target, background_pool)
    Repo.put_dynamic_repo(@foreground)
    fixture_count = Repo.aggregate(from(a in Article, where: a.thread == :post), :count)
    assert fixture_count in [0, 64]
    previous_sources = Repo.aggregate(InteractionEvent, :count)
    resume? = System.get_env("INTERACTION_A8_RESUME") == "1"

    if resume? do
      assert(fixture_count == 64 and previous_sources > 0)
    else
      assert(previous_sources == 0 and Repo.aggregate(ConsumerTodo, :count) == 0)
    end

    {community, targets, actors} = fixtures(fixture_count)
    first = hd(targets)

    paths =
      Map.new(targets, fn article ->
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        {article.id,
         %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}}
      end)

    mixed? = System.get_env("INTERACTION_A8_MIXED") == "1"
    previous_env = Application.get_env(:groupher_server, :env)

    if mixed?, do: Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, previous_env) end)

    recovery_only? = System.get_env("INTERACTION_A8_RECOVER_ONLY") == "1"
    previous_roles = pending_roles()

    recovery_analysis_ids =
      if recovery_only?,
        do:
          Repo.all(
            from(e in InteractionEvent,
              where: e.wakeup_pending and e.target_type == :article,
              select: e.id
            )
          ),
        else: []

    recovery_started = System.monotonic_time(:millisecond)

    start_supervised!(
      {Oban,
       repo: Repo,
       get_dynamic_repo: fn -> GroupherServer.InteractionRepo end,
       queues: [
         interaction_dispatch: 1,
         interaction_stats: 2,
         interaction_preview: 1,
         interaction_effects: 2,
         ticket_feedback: 1
       ],
       plugins: [],
       testing: :disabled,
       log: false}
    )

    start_supervised!(InteractionDispatcher)

    sustained? = System.get_env("INTERACTION_A8_SUSTAINED") == "1"
    mixed = if mixed?, do: mixed_fixtures(community, targets, actors, sustained?), else: nil
    initial_pending = previous_roles |> Map.values() |> Enum.sum()
    recovery_complete = await_drain(recovery_started + 30_000)

    eventually_recovered =
      recovery_complete or (recovery_only? and await_drain(recovery_started + 600_000))

    recovery_ms = System.monotonic_time(:millisecond) - recovery_started

    seconds = String.to_integer(System.get_env("INTERACTION_A8_SECONDS", "30"))
    pairs = String.to_integer(System.get_env("INTERACTION_A8_PAIRS", "3"))

    concurrency =
      System.get_env("INTERACTION_A8_CONCURRENCY", "4,12,24")
      |> String.split(",")
      |> Enum.map(&String.to_integer/1)

    modes =
      case System.get_env("INTERACTION_A8_MODE") do
        nil -> [:hotspot, :distributed]
        "hotspot" -> [:hotspot]
        "distributed" -> [:distributed]
      end

    output = System.fetch_env!("INTERACTION_A8_REPORT")

    report = %{
      revision: revision,
      modes: modes,
      sustained: sustained?,
      mixed_article_targets:
        if(mixed,
          do: mixed.distributed |> Enum.map(& &1.article_id) |> Enum.uniq() |> length(),
          else: nil
        ),
      database: target[:database],
      foreground_pool: 12,
      background_pool: background_pool,
      duration_seconds: seconds,
      pairs: pairs,
      workload: if(mixed?, do: "mixed", else: "post_upvote"),
      prior_source_count: previous_sources,
      prior_pending: initial_pending,
      prior_pending_roles: previous_roles,
      recovery_ms: recovery_ms,
      windows: []
    }

    report = if s2?, do: Map.put(report, :s2_source, s2_revision || s2_source(root)), else: report
    File.write!(output, Jason.encode!(report, pretty: true))

    case {recovery_only?, System.get_env("INTERACTION_A8_DOWNTIME_SECONDS"),
          System.get_env("INTERACTION_A8_ANALYSIS_DOWNTIME_SECONDS")} do
      {true, nil, nil} when s2? and not mixed? ->
        post_recovery_report(report, targets, output, recovery_complete, eventually_recovered)

      {true, nil, nil} ->
        assert mixed?

        recovery_report(
          report,
          mixed,
          output,
          recovery_complete,
          eventually_recovered,
          recovery_analysis_ids
        )

      {false, nil, nil} ->
        assert recovery_complete

        run_windows(
          report,
          concurrency,
          modes,
          pairs,
          seconds,
          targets,
          first,
          paths,
          mixed,
          actors,
          output,
          {counters, roles}
        )

      {false, value, nil} ->
        assert recovery_complete
        assert mixed?
        downtime_seconds = String.to_integer(value)
        fast? = diagnostic and System.get_env("INTERACTION_A8_DIAGNOSTIC_FAST_OUTAGE") == "1"
        assert downtime_seconds in [5, 3_600] or (fast? and downtime_seconds in 30..300)

        run_downtime(
          report,
          mixed,
          Enum.take(actors, 4),
          downtime_seconds,
          output,
          :dispatcher,
          {counters, roles},
          fast?
        )

      {false, nil, value} ->
        assert recovery_complete
        assert mixed?
        downtime_seconds = String.to_integer(value)
        fast? = diagnostic and System.get_env("INTERACTION_A8_DIAGNOSTIC_FAST_OUTAGE") == "1"
        assert downtime_seconds in [5, 3_600] or (fast? and downtime_seconds in 30..300)

        run_downtime(
          report,
          mixed,
          Enum.take(actors, 4),
          downtime_seconds,
          output,
          :analysis,
          {counters, roles},
          fast?
        )
    end
  after
    :telemetry.detach({__MODULE__, :sql_metrics})
    :telemetry.detach({__MODULE__, :role_metrics})
    Repo.put_dynamic_repo(Repo)
  end

  defp post_recovery_report(report, targets, output, within_budget, recovered) do
    ids = Repo.all(from(e in InteractionEvent, select: e.id))

    mismatches =
      Enum.count(targets, fn article ->
        not matched_dimension?(%{
          target_type: "article",
          target_id: article.id,
          type: "upvote",
          emotion: "fixed"
        })
      end)

    result =
      Map.merge(report, %{
        workload: "post_restart_recovery",
        within_recovery_budget: within_budget and report.recovery_ms <= 30_000,
        recovered: recovered,
        after_recovery: pending_roles(),
        source_count: length(ids),
        mismatches: mismatches,
        analysis_missing: missing_analysis(ids)
      })

    File.write!(output, Jason.encode!(result, pretty: true))
    assert result.source_count == report.prior_source_count
    assert result.recovered and result.mismatches == 0 and result.analysis_missing == 0
  end

  defp recovery_report(report, mixed, output, within_budget, recovered, analysis_ids) do
    mismatches = Enum.reject(mixed.distributed, &matched_dimension?/1)
    {:ok, feedback} = CMS.Tickets.post_feedback(mixed.ticket.community, mixed.ticket.article.id)

    votes =
      Repo.aggregate(
        from(f in ArticleUpvote, where: f.article_id == ^mixed.ticket.article.id),
        :count
      )

    result =
      Map.merge(report, %{
        workload: "mixed_restart_recovery",
        within_recovery_budget: within_budget and report.recovery_ms <= 30_000,
        recovered: recovered,
        after_recovery: pending_roles(),
        mismatches: length(mismatches) + if(feedback.metrics.upvotes == votes, do: 0, else: 1),
        analysis_sources: length(analysis_ids),
        analysis_missing: missing_analysis(analysis_ids)
      })

    File.write!(output, Jason.encode!(result, pretty: true))
    assert result.recovered and result.mismatches == 0 and result.analysis_missing == 0
    assert result.within_recovery_budget
  end

  defp run_windows(
         report,
         concurrency,
         modes,
         pairs,
         seconds,
         targets,
         first,
         paths,
         mixed,
         actors,
         output,
         counters
       ) do
    report =
      Enum.reduce_while(
        for(
          lanes <- concurrency,
          pair <- 1..pairs,
          mode <- modes,
          do: {lanes, pair, mode}
        ),
        report,
        fn {lanes, pair, mode}, report ->
          selected = if mode == :hotspot, do: [first], else: targets

          resources_before = resource_snapshot(counters)

          result =
            if mixed do
              specs = if mode == :hotspot, do: mixed.hotspot, else: mixed.distributed
              mixed_window(specs, mixed, Enum.take(actors, lanes), seconds, counters)
            else
              window(selected, paths, Enum.take(actors, lanes), seconds, counters)
            end

          resources_after = resource_snapshot(counters)

          result =
            Map.merge(result, %{
              lanes: lanes,
              pair: pair,
              mode: mode,
              resources: resource_delta(resources_before, resources_after)
            })

          report = Map.update!(report, :windows, &(&1 ++ [result]))
          File.write!(output, Jason.encode!(report, pretty: true))
          IO.puts("A8 window #{lanes}/#{pair}/#{mode}: #{inspect(result, limit: 30)}")

          if result.drain_complete and result.errors == 0 and result.reader_errors == 0 and
               result.mismatches == 0 do
            {:cont, report}
          else
            {:halt, report}
          end
        end
      )

    File.write!(output, Jason.encode!(report, pretty: true))

    assert length(report.windows) == length(concurrency) * pairs * length(modes)

    assert Enum.all?(
             report.windows,
             &(&1.errors == 0 and &1.reader_errors == 0 and &1.drain_complete and
                 &1.mismatches == 0)
           )
  end

  defp run_downtime(report, mixed, actors, seconds, output, role, counters, fast?) do
    queue = if role == :dispatcher, do: :interaction_dispatch, else: :interaction_effects
    if role == :dispatcher, do: assert(:ok = stop_supervised(InteractionDispatcher))
    assert :ok = Oban.pause_queue(queue: queue)
    Process.sleep(1_000)

    interval = if fast?, do: 0, else: 1_000
    history = if role == :analysis, do: history_fixture(mixed, actors), else: nil
    started = System.monotonic_time(:millisecond)
    started_at = DateTime.utc_now(:second)
    deadline = started + seconds * 1_000
    specs = mixed.distributed
    existing = mixed_existing(specs)

    writers =
      for {actor, lane} <- Enum.with_index(actors) do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)

          states =
            Map.new(existing, fn {spec, users} -> {spec, MapSet.member?(users, actor.id)} end)

          mixed_operations(
            deadline,
            specs,
            actor,
            mixed.folders[actor.id],
            states,
            lane,
            [],
            interval
          )
        end)
      end

    observer =
      Task.async(fn ->
        Repo.put_dynamic_repo(@foreground)
        downtime_samples(deadline, started, report, output, [])
      end)

    rows = Enum.flat_map(writers, &Task.await(&1, seconds * 1_000 + 30_000))
    samples = Task.await(observer, 70_000)
    stopped_ms = System.monotonic_time(:millisecond) - started
    before = pending_roles()
    confirmed = Enum.count(rows, & &1.ok)

    analysis_ids =
      if role == :analysis do
        actor_ids = Enum.map(actors, & &1.id)

        ids =
          Repo.all(
            from(e in InteractionEvent,
              where: e.target_type == :article and e.inserted_at >= ^started_at,
              where: e.identity_ref in ^actor_ids,
              select: e.id
            )
          )

        assert ids != []
        assert missing_analysis(ids) == length(ids)
        ids
      else
        assert before["source"] == confirmed
        []
      end

    before_history = if history, do: history_snapshot(history), else: nil
    resources_before = resource_snapshot(counters)
    assert :ok = Oban.resume_queue(queue: queue)
    if role == :dispatcher, do: start_supervised!(InteractionDispatcher)
    recovery_started = System.monotonic_time(:millisecond)

    lock_observer =
      if System.get_env("INTERACTION_A8_DETAIL_SQL") == "1" do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)
          recovery_wait_samples(recovery_started, [])
        end)
      end

    late_history =
      if history do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)
          Process.sleep(1_000)
          historical_vote(history.article, history.older_actor, history.earliest)
        end)
      end

    probe =
      Task.async(fn ->
        Repo.put_dynamic_repo(@foreground)
        sentinel_until(recovery_started + 10_000, mixed.sentinel, [])
      end)

    within_budget = await_drain(recovery_started + 30_000)
    recovered = within_budget or await_drain(recovery_started + 600_000)
    visibility = Task.await(probe, 30_000)
    older_event_id = if late_history, do: Task.await(late_history, 30_000), else: nil
    recovered = recovered and await_drain(recovery_started + 600_000)
    history_result = if history, do: await_history(history, recovery_started + 600_000), else: nil
    recovery_ms = System.monotonic_time(:millisecond) - recovery_started

    recovery_waits =
      if lock_observer do
        send(lock_observer.pid, :stop)
        Task.await(lock_observer, 5_000)
      else
        []
      end

    recovery_resources = resource_delta(resources_before, resource_snapshot(counters))
    mismatches = Enum.reject(specs, &matched_dimension?/1)

    {:ok, feedback} = CMS.Tickets.post_feedback(mixed.ticket.community, mixed.ticket.article.id)

    factual_votes =
      Repo.aggregate(
        from(f in ArticleUpvote, where: f.article_id == ^mixed.ticket.article.id),
        :count
      )

    discrepancy_count =
      length(mismatches) + if(feedback.metrics.upvotes == factual_votes, do: 0, else: 1)

    result =
      Map.merge(report, %{
        workload: "mixed_#{role}_downtime",
        paused_queue: queue,
        analysis_pending_before_restart: length(analysis_ids),
        analysis_missing_after_recovery: missing_analysis(analysis_ids),
        history_before_restart: before_history,
        history_after_recovery: history_result,
        history_older_source_confirmed:
          if(older_event_id, do: missing_analysis([older_event_id]) == 0, else: nil),
        stopped_ms: stopped_ms,
        duration_seconds: seconds,
        lanes: length(actors),
        lane_interval_ms: interval,
        diagnostic_fast_outage: fast?,
        recovery_resources: recovery_resources,
        recovery_waits: recovery_waits,
        confirmed: confirmed,
        errors: length(rows) - confirmed,
        before_restart: before,
        samples: samples,
        within_recovery_budget: within_budget and recovery_ms <= 30_000,
        recovered: recovered,
        recovery_ms: recovery_ms,
        after_recovery: pending_roles(),
        mismatches: discrepancy_count,
        visibility_samples: visibility
      })

    File.write!(output, Jason.encode!(result, pretty: true))
    assert result.errors == 0 and result.recovered and result.mismatches == 0
    assert result.analysis_missing_after_recovery == 0

    if history do
      assert result.history_before_restart.status == :partial
      assert result.history_after_recovery.status == :complete
      assert result.history_after_recovery.value == 2
      assert result.history_older_source_confirmed
    end

    assert result.within_recovery_budget
  end

  defp history_fixture(mixed, actors) do
    owner = mixed.sentinel.actor
    excluded = [owner.id | Enum.map(actors, & &1.id)]

    [actor, older_actor] =
      Repo.all(from(u in User, where: u.id not in ^excluded, order_by: u.id, limit: 2))

    {_, article, _, _} = mock_article(:doc, mixed.ticket.community, owner)
    calendar = GroupherServer.Analysis.ArticleInsights.Calendar
    end_at = calendar.floor(DateTime.utc_now(:second), :hour)
    earliest = DateTime.add(end_at, -9, :day)
    earlier = DateTime.add(end_at, -2, :day)

    Repo.update_all(from(a in Article, where: a.id == ^article.id),
      set: [inserted_at: DateTime.add(earliest, -1, :day)]
    )

    historical_vote(article, actor, earlier)
    %{article: article, older_actor: older_actor, earliest: earliest, end_at: end_at}
  end

  defp historical_vote(article, actor, occurred_at) do
    command = Ecto.UUID.generate()

    {:ok, source} =
      Repo.transact_result(fn ->
        with {:ok, _} <- CMS.Interactions.upvote(article, actor, command) do
          receipt =
            Repo.get_by!(CMS.Model.CommandReceipt,
              command_id: command,
              initiator_key: to_string(actor.id)
            )

          source = Repo.get_by!(InteractionEvent, operation_ref: receipt.operation_ref)
          Repo.update(Ecto.Changeset.change(source, occurred_at: occurred_at))
        end
      end)

    source.id
  end

  defp history_snapshot(history) do
    start = DateTime.add(history.end_at, -1, :hour)

    {:ok, {points, []}} =
      GroupherServer.Analysis.InteractionSnapshots.read_series(
        history.article,
        %{from: start, to: history.end_at, interval: :hour},
        nil
      )

    Map.fetch!(points, start)
  end

  defp await_history(history, deadline) do
    snapshot = history_snapshot(history)

    if snapshot.status == :complete or System.monotonic_time(:millisecond) >= deadline do
      snapshot
    else
      Process.sleep(200)
      await_history(history, deadline)
    end
  end

  defp missing_analysis(ids) do
    Repo.aggregate(
      from(e in InteractionEvent,
        left_join: a in GroupherServer.Analysis.Model.InteractionAction,
        on: a.event_id == e.id,
        where: e.id in ^ids and is_nil(a.aggregated_at)
      ),
      :count
    )
  end

  # Diagnostic only; classify active queries without exporting SQL, account IDs
  # or connection metadata. Formal samples do not add this database observer.
  defp recovery_wait_samples(started, samples) do
    now = System.monotonic_time(:millisecond)

    active =
      from(a in "pg_stat_activity",
        prefix: "pg_catalog",
        where:
          a.datname == fragment("current_database()") and a.pid != fragment("pg_backend_pid()") and
            a.state == "active",
        select: %{
          wait_type: coalesce(a.wait_event_type, "CPU"),
          wait: coalesce(a.wait_event, ""),
          role:
            fragment(
              "CASE WHEN ? LIKE '%interaction_consumer_progress%' THEN 'progress' WHEN ? LIKE '%interaction_todos%' THEN 'todo' WHEN ? LIKE '%interaction_events%' THEN 'source' WHEN ? LIKE '%interaction_reaction_stats%' THEN 'stats' WHEN ? LIKE '%notice_actors%' THEN 'notice_actors' WHEN ? LIKE '%notices%' THEN 'notice' WHEN ? LIKE '%oban_jobs%' THEN 'job' ELSE 'other' END",
              a.query,
              a.query,
              a.query,
              a.query,
              a.query,
              a.query,
              a.query
            )
        }
      )

    rows =
      Repo.all(
        from(a in subquery(active),
          group_by: [a.wait_type, a.wait, a.role],
          select: [a.wait_type, a.wait, a.role, count()]
        )
      )

    sample = %{elapsed_ms: now - started, waits: rows}

    receive do
      :stop -> Enum.reverse([sample | samples])
    after
      150 -> recovery_wait_samples(started, [sample | samples])
    end
  end

  defp downtime_samples(deadline, started, report, output, samples) do
    now = System.monotonic_time(:millisecond)
    sample = %{elapsed_ms: now - started, roles: pending_roles()}
    samples = [sample | samples]

    File.write!(
      output,
      Jason.encode!(Map.put(report, :downtime_samples, Enum.reverse(samples)), pretty: true)
    )

    if now < deadline do
      Process.sleep(min(60_000, deadline - now))
      downtime_samples(deadline, started, report, output, samples)
    else
      Enum.reverse(samples)
    end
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

  defp s2_source(root) do
    {sha, 0} = System.cmd("git", ["rev-parse", "HEAD"], cd: root)

    {diff, 0} =
      System.cmd("git", ["diff", "HEAD", "--", "backend/api/lib", "backend/api/config"], cd: root)

    assert diff == ""

    dispatcher = to_string(:code.which(InteractionDispatcher))
    assert String.starts_with?(dispatcher, Path.join(root, "backend/api/_build/test/"))

    %{
      sha: String.trim(sha),
      dispatcher_sha256:
        :crypto.hash(:sha256, File.read!(dispatcher)) |> Base.encode16(case: :lower)
    }
  end

  defp start_repo(name, target, pool_size) do
    start_supervised!(
      Supervisor.child_spec(
        {Repo,
         Keyword.merge(target,
           name: name,
           pool: DBConnection.ConnectionPool,
           pool_size: pool_size,
           telemetry_prefix: [
             :groupher_server,
             if(name == @foreground,
               do: :interaction_a8_foreground,
               else: :interaction_a8_background
             )
           ]
         )},
        id: name
      )
    )
  end

  defp window(targets, paths, actors, seconds, {_counters, role_metrics}) do
    ids = Enum.map(targets, & &1.id)
    # Every lane reads its current relation before alternating each independent target.
    existing =
      Repo.all(
        from(f in ArticleUpvote, where: f.article_id in ^ids, select: {f.article_id, f.user_id})
      )
      |> MapSet.new()

    started = System.monotonic_time(:millisecond)
    deadline = started + seconds * 1_000

    reader =
      Task.async(fn ->
        Repo.put_dynamic_repo(@foreground)
        probe_until(deadline, ids, paths, hd(actors), [], role_metrics)
      end)

    lock_observer =
      if System.get_env("INTERACTION_S1_REVISION") || System.get_env("INTERACTION_S2") == "1" do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)
          recovery_wait_samples(started, [])
        end)
      end

    rate = s2_input_rate()

    tasks =
      for {actor, lane} <- Enum.with_index(actors) do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)
          states = Map.new(ids, &{&1, MapSet.member?(existing, {&1, actor.id})})
          pacing = if rate, do: {started, rate, length(actors), lane}, else: nil
          operations(deadline, ids, paths, actor, states, lane, [], pacing)
        end)
      end

    rows = tasks |> Enum.flat_map(&Task.await(&1, 90_000 + seconds * 1_000))
    # A paced lane can finish early when its next slot is outside the window.
    # Retain the whole configured input window and include any in-flight writes.
    Process.sleep(max(deadline - System.monotonic_time(:millisecond), 0))
    drain_started = System.monotonic_time(:millisecond)
    elapsed = drain_started - started

    if lock_observer, do: send(lock_observer.pid, :stop)
    drain_budget = if System.get_env("INTERACTION_S1_REVISION"), do: 120_000, else: 30_000
    drained = await_drain(drain_started + drain_budget)
    drain_ms = System.monotonic_time(:millisecond) - drain_started
    probes = Task.await(reader, 90_000 + seconds * 1_000)
    lock_samples = if lock_observer, do: Task.await(lock_observer, 90_000), else: []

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

    result = %{
      lock_samples: lock_samples,
      request_throughput: length(rows) * 1_000 / max(elapsed, 1),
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
      pending_samples:
        Enum.map(
          probes,
          &Map.take(&1, [:at, :pending, :roles, :oldest_pending_age_ms, :role_snapshot])
        ),
      source_count: Repo.aggregate(InteractionEvent, :count),
      publication_count: Repo.aggregate(Publication, :count),
      error_examples: rows |> Enum.reject(& &1.ok) |> Enum.take(3)
    }

    if rate do
      Map.merge(result, %{
        target_input_rate: rate,
        planned_attempts: rate * seconds,
        missed_attempts: max(rate * seconds - length(rows), 0)
      })
    else
      result
    end
  end

  defp s2_input_rate do
    case System.get_env("INTERACTION_S2_INPUT_RATE") do
      nil ->
        nil

      value ->
        assert System.get_env("INTERACTION_S2") == "1"
        rate = String.to_integer(value)
        assert rate > 0
        rate
    end
  end

  defp operations(deadline, ids, paths, actor, states, index, rows, pacing) do
    pacing = await_input_slot(pacing, deadline)

    if pacing == :stop or System.monotonic_time(:millisecond) >= deadline do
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
      operations(deadline, ids, paths, actor, states, index + 1, [row | rows], pacing)
    end
  end

  defp await_input_slot(nil, _deadline), do: nil

  defp await_input_slot({started, rate, lanes, slot}, deadline) do
    now = System.monotonic_time(:millisecond)
    # Skip elapsed slots instead of replaying them as a burst after a slow request.
    current_slot =
      max(slot, slot + max(div((now - started) * rate - slot * 1_000, lanes * 1_000), 0) * lanes)

    due = started + div(current_slot * 1_000, rate)

    if due >= deadline or now >= deadline do
      :stop
    else
      Process.sleep(max(due - now, 0))
      {started, rate, lanes, current_slot + lanes}
    end
  end

  defp probe_until(deadline, ids, paths, actor, rows, role_metrics) do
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

      ages =
        if System.get_env("INTERACTION_S2") == "1" and rem(length(rows), 10) == 0 do
          oldest_pending_ages()
        end

      role_snapshot = s2_role_snapshot(length(rows), role_metrics)
      Process.sleep(250)

      probe_until(
        deadline,
        ids,
        paths,
        actor,
        [
          %{
            at: System.system_time(:millisecond),
            pending: pending,
            roles: roles,
            latency: latency,
            ok: not Map.has_key?(result, "errors")
          }
          |> then(fn sample ->
            if System.get_env("INTERACTION_S2") == "1" do
              Map.merge(sample, %{oldest_pending_age_ms: ages, role_snapshot: role_snapshot})
            else
              sample
            end
          end)
          | rows
        ],
        role_metrics
      )
    end
  end

  defp mixed_fixtures(community, posts, actors, sustained?) do
    alias Accounts.Model.CollectFolder
    alias CMS.Model.Comment
    alias CMS.Tickets.Model.FeedbackPath

    owner = Repo.one!(from(u in User, where: u.id not in ^Enum.map(actors, & &1.id)))

    others =
      for thread <- [:blog, :changelog, :doc] do
        case Repo.one(from(a in Article, where: a.thread == ^thread, limit: 1)) do
          nil -> elem(mock_article(thread, community, owner), 1)
          article -> article
        end
      end

    sentinel = Enum.at(posts, 8)

    selected_posts =
      if sustained? do
        posts |> Enum.reject(&(&1.id == sentinel.id)) |> Enum.take(61)
      else
        Enum.take(posts, 8)
      end

    articles = selected_posts ++ others

    folders =
      Map.new(actors, fn actor ->
        folder =
          Repo.get_by(CollectFolder, user_id: actor.id, title: "A8 mixed interactions") ||
            elem(
              Accounts.create_collect_folder(
                %{title: "A8 mixed interactions", private: true},
                actor
              ),
              1
            )

        {actor.id, folder.id}
      end)

    post = hd(posts)

    unless Repo.exists?(from(p in FeedbackPath, where: p.post_id == ^post.id)) do
      permissions =
        ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.assign ticket.manage_case ticket.manage_visibility)

      {:ok, _} =
        GroupherServer.Test.PassportFixture.grant_community(
          owner,
          community.slug,
          Map.new(permissions, &{&1, true})
        )

      {:ok, ticket} =
        CMS.Tickets.create_from_post(
          community,
          post.id,
          %{title: "A8 source feedback", digest: "Mixed load"},
          owner,
          Ecto.UUID.generate()
        )

      {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, owner)

      {:ok, _} =
        CMS.Tickets.publish(
          community,
          ticket.id,
          "Reviewed",
          draft.working_copy_revision,
          draft.lifecycle_version,
          draft.workflow_version,
          owner,
          Ecto.UUID.generate(),
          draft.publication_preview
        )
    end

    specs =
      Enum.flat_map(articles, fn article ->
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

        path = %{
          community: community.slug,
          thread: article.thread |> Atom.to_string() |> String.upcase(),
          innerId: to_string(binding.inner_id)
        }

        comment =
          Repo.one(
            from(c in Comment, where: c.article_id == ^article.id, order_by: c.id, limit: 1)
          )

        comment =
          comment ||
            elem(
              CMS.Comments.create_comment(
                community,
                article.thread,
                binding.inner_id,
                mock_comment(),
                owner,
                Ecto.UUID.generate()
              ),
              1
            )

        base = %{
          path: path,
          article_id: article.id,
          target_id: article.id,
          target_type: "article",
          thread: article.thread
        }

        comment_base =
          %{base | target_id: comment.id, target_type: "comment"}
          |> Map.put(:comment_inner_id, to_string(comment.inner_id))

        specs = [
          Map.merge(base, %{type: "upvote", emotion: "fixed"}),
          Map.merge(base, %{type: "emotion", emotion: "heart"}),
          Map.merge(comment_base, %{type: "upvote", emotion: "fixed"}),
          Map.merge(comment_base, %{type: "emotion", emotion: "heart"})
        ]

        if article.thread in [:post, :blog, :changelog, :doc] do
          [Map.merge(base, %{type: "collect", emotion: "fixed"}) | specs]
        else
          specs
        end
      end)

    sentinel_binding =
      Repo.get_by!(ArticleBinding, article_id: sentinel.id, community_id: community.id)

    sentinel_path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(sentinel_binding.inner_id)
    }

    %{
      distributed: specs,
      hotspot: Enum.filter(specs, &(&1.article_id == post.id)),
      folders: folders,
      sentinel: %{article: sentinel, actor: owner, path: sentinel_path},
      ticket: %{article: post, community: community}
    }
  end

  defp mixed_existing(specs) do
    Map.new(specs, fn spec ->
      dim =
        CMS.Interactions.Projection.AsyncFacts.dimension(
          spec.target_type,
          spec.type,
          spec.emotion
        )

      users =
        Repo.all(
          from(f in dim.fact, where: field(f, ^dim.field) == ^spec.target_id, select: f.user_id)
        )

      {spec, MapSet.new(users)}
    end)
  end

  defp mixed_window(specs, mixed, actors, seconds, {_counters, role_metrics}) do
    folders = mixed.folders
    sustained? = System.get_env("INTERACTION_A8_SUSTAINED") == "1"
    since = DateTime.utc_now(:second)

    existing = mixed_existing(specs)

    deadline = System.monotonic_time(:millisecond) + seconds * 1_000

    reader =
      Task.async(fn ->
        Repo.put_dynamic_repo(@foreground)
        mixed_probes(deadline, specs, hd(actors), 0, [], sustained?, role_metrics)
      end)

    sentinel =
      Task.async(fn ->
        Repo.put_dynamic_repo(@foreground)
        sentinel_until(deadline, mixed.sentinel, [])
      end)

    started = System.monotonic_time(:millisecond)

    tasks =
      for {actor, lane} <- Enum.with_index(actors) do
        Task.async(fn ->
          Repo.put_dynamic_repo(@foreground)

          states =
            Map.new(existing, fn {spec, users} -> {spec, MapSet.member?(users, actor.id)} end)

          mixed_operations(deadline, specs, actor, folders[actor.id], states, lane, [])
        end)
      end

    rows = Enum.flat_map(tasks, &Task.await(&1, 90_000 + seconds * 1_000))
    probes = Task.await(reader, 90_000 + seconds * 1_000)
    visibility = Task.await(sentinel, 90_000 + seconds * 1_000)
    elapsed = System.monotonic_time(:millisecond) - started
    drain_started = System.monotonic_time(:millisecond)
    drained = await_drain(drain_started + 30_000)
    drain_ms = System.monotonic_time(:millisecond) - drain_started
    mismatches = Enum.reject(specs, &matched_dimension?/1)

    reconciliation =
      if sustained?, do: sustained_reconciliation(specs, mixed, actors, since), else: nil

    ticket = mixed.ticket
    {:ok, feedback} = CMS.Tickets.post_feedback(ticket.community, ticket.article.id)

    factual_votes =
      Repo.aggregate(from(f in ArticleUpvote, where: f.article_id == ^ticket.article.id), :count)

    ticket_mismatch = feedback.metrics.upvotes != factual_votes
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
      mismatches:
        length(mismatches) + if(ticket_mismatch, do: 1, else: 0) +
          if(reconciliation,
            do: reconciliation.analysis_missing + reconciliation.unfinished,
            else: 0
          ),
      sustained_reconciliation: reconciliation,
      ticket_feedback: %{facts: factual_votes, published: feedback.metrics.upvotes},
      visibility_samples: visibility,
      mismatch_dimensions:
        Enum.map(mismatches, &Map.take(&1, [:target_type, :type, :emotion, :thread])),
      pending_max: Enum.max(Enum.map(probes, & &1.pending), fn -> 0 end),
      pending_samples:
        Enum.map(
          probes,
          &Map.take(&1, [:at, :pending, :roles, :oldest_pending_age_ms, :role_snapshot])
        ),
      source_count: Repo.aggregate(InteractionEvent, :count),
      publication_count: Repo.aggregate(Publication, :count),
      operation_counts: Enum.frequencies_by(successful, & &1.operation),
      error_examples: rows |> Enum.reject(& &1.ok) |> Enum.take(3)
    }
  end

  defp sentinel_until(deadline, sentinel, rows) do
    Process.put(:interaction_a8_role, "sentinel")
    now = System.monotonic_time(:millisecond)

    if now >= deadline do
      rows
    else
      facts = from(f in ArticleUpvote, where: f.article_id == ^sentinel.article.id)
      active? = Repo.exists?(from(f in facts, where: f.user_id == ^sentinel.actor.id))
      expected_count = Repo.aggregate(facts, :count) + if(active?, do: -1, else: 1)
      command = if active?, do: "undoUpvotePost", else: "upvotePost"

      query =
        "mutation Sample($article: ArticlePathInput!, $commandId: ID!) { #{command}(article: $article, commandId: $commandId) { reactionOutcome } }"

      command_id = Ecto.UUID.generate()
      started = System.monotonic_time(:microsecond)

      result =
        post(simu_conn(:user, sentinel.actor), "/graphql", %{
          query: query,
          variables: %{article: sentinel.path, commandId: command_id}
        })
        |> json_response(200)

      finished = System.monotonic_time(:microsecond)
      ok = get_in(result, ["data", command, "reactionOutcome"]) == "CHANGED"

      sample = %{
        ok: ok,
        action: command,
        request_us: finished - started,
        stats_lower_us: 0,
        stats_upper_us: nil,
        preview_lower_us: 0,
        preview_upper_us: nil,
        probe_errors: 0
      }

      sample =
        if ok do
          sample =
            if System.get_env("INTERACTION_A8_STAGE_TRACE") == "1" do
              Map.put(sample, :stage_trace, [])
            else
              sample
            end

          observe_sentinel(sentinel, expected_count, not active?, finished, sample, command_id)
        else
          sample
        end

      Process.sleep(400)

      if sample.stats_upper_us && sample.preview_upper_us do
        sentinel_until(deadline, sentinel, [sample | rows])
      else
        [sample | rows]
      end
    end
  end

  defp observe_sentinel(sentinel, expected_count, present?, finished, sample, command_id) do
    start = System.monotonic_time(:microsecond)

    if start - finished >= 5_000_000 do
      sample
    else
      sample = trace_sentinel_stage(sample, sentinel, command_id, finished)
      start = System.monotonic_time(:microsecond)

      stats_query =
        "query Stats($community: String!, $ids: [ID!]!) { articleStats(community: $community, thread: POST, innerIds: $ids) { upvotesCount } }"

      stats =
        post(simu_conn(:guest), "/graphql", %{
          query: stats_query,
          variables: %{community: sentinel.path.community, ids: [sentinel.path.innerId]}
        })
        |> json_response(200)

      stats_end = System.monotonic_time(:microsecond)
      count = get_in(stats, ["data", "articleStats", Access.at(0), "upvotesCount"])

      sample =
        observe_value(
          sample,
          :stats,
          count == expected_count,
          not is_nil(count),
          start - finished,
          stats_end - finished
        )

      preview_start = System.monotonic_time(:microsecond)

      preview_query =
        "query Preview($article: ArticlePathInput!) { reactionMemberPreview(article: $article, type: UPVOTE) { previewPending latestUsers { login } } }"

      preview =
        post(simu_conn(:guest), "/graphql", %{
          query: preview_query,
          variables: %{article: sentinel.path}
        })
        |> json_response(200)

      preview_end = System.monotonic_time(:microsecond)
      users = get_in(preview, ["data", "reactionMemberPreview", "latestUsers"])

      visible =
        is_list(users) && Enum.any?(users, &(&1["login"] == sentinel.actor.login)) == present?

      sample =
        observe_value(
          sample,
          :preview,
          visible,
          is_list(users),
          preview_start - finished,
          preview_end - finished
        )

      if sample.stats_upper_us && sample.preview_upper_us do
        sample
      else
        Process.sleep(100)
        observe_sentinel(sentinel, expected_count, present?, finished, sample, command_id)
      end
    end
  end

  defp observe_value(sample, kind, hit?, valid?, lower, upper) do
    {lower_key, upper_key} =
      if kind == :stats,
        do: {:stats_lower_us, :stats_upper_us},
        else: {:preview_lower_us, :preview_upper_us}

    cond do
      not valid? -> Map.update!(sample, :probe_errors, &(&1 + 1))
      sample[upper_key] -> sample
      hit? -> Map.put(sample, upper_key, upper)
      true -> Map.put(sample, lower_key, lower)
    end
  end

  defp trace_sentinel_stage(sample, sentinel, command_id, finished) do
    if Map.has_key?(sample, :stage_trace) do
      started = System.monotonic_time(:microsecond)
      actor_key = Integer.to_string(sentinel.actor.id)

      row =
        Repo.one(
          from(r in CommandReceipt,
            join: e in InteractionEvent,
            on: e.operation_ref == r.operation_ref,
            left_join: t in ConsumerTodo,
            on: t.event_id == e.id and t.consumer == "stats",
            left_join: p in ConsumerProgress,
            on:
              p.consumer == "preview" and p.target_type == "article" and
                p.target_ref == e.stable_target_ref and p.type == "upvote" and
                p.emotion == "fixed" and
                p.scope_ref == "stable",
            where:
              r.initiator_type == "user" and r.initiator_key == ^actor_key and
                r.command_id == ^command_id,
            select: %{
              source_pending: e.wakeup_pending,
              stats_status: t.status,
              preview_requested: p.requested,
              preview_applied: p.applied
            }
          )
        )

      observation = %{
        start_us: started - finished,
        end_us: System.monotonic_time(:microsecond) - finished,
        state: row
      }

      Map.update!(sample, :stage_trace, &(&1 ++ [observation]))
    else
      sample
    end
  end

  defp mixed_operations(deadline, specs, actor, folder, states, index, rows, interval \\ 0) do
    Process.put(:interaction_a8_role, "foreground_writer")

    if System.monotonic_time(:millisecond) >= deadline do
      rows
    else
      spec = Enum.at(specs, rem(index, length(specs)))
      current = Map.fetch!(states, spec)
      {operation, query, variables} = mixed_command(spec, not current, folder)
      start = System.monotonic_time(:microsecond)

      result =
        post(simu_conn(:user, actor), "/graphql", %{
          query: query,
          variables: Map.put(variables, :commandId, Ecto.UUID.generate())
        })
        |> json_response(200)

      latency = System.monotonic_time(:microsecond) - start
      ok = not Map.has_key?(result, "errors") and not is_nil(get_in(result, ["data", operation]))
      states = if ok, do: Map.put(states, spec, not current), else: states

      row = %{
        operation: operation,
        ok: ok,
        latency: latency,
        error: if(ok, do: nil, else: Map.get(result, "errors"))
      }

      if interval > 0, do: Process.sleep(interval)
      mixed_operations(deadline, specs, actor, folder, states, index + 1, [row | rows], interval)
    end
  end

  defp mixed_command(%{type: "collect"} = spec, add?, folder) do
    operation = if add?, do: "addToCollect", else: "removeFromCollect"

    query =
      "mutation Collect($article: ArticlePathInput!, $folder: ID!, $commandId: ID!) { #{operation}(article: $article, folderId: $folder, commandId: $commandId) { articleStats { collectsCount interactionRevision } interactionState { viewerHasCollected } } }"

    {operation, query, %{article: spec.path, folder: to_string(folder)}}
  end

  defp mixed_command(spec, add?, _folder) do
    target =
      if spec.target_type == "comment",
        do: "Comment",
        else: spec.thread |> Atom.to_string() |> String.capitalize()

    prefix =
      case {spec.type, add?} do
        {"upvote", true} -> "upvote"
        {"upvote", false} -> "undoUpvote"
        {"emotion", true} -> "emotionTo"
        {"emotion", false} -> "undoEmotionTo"
      end

    operation = prefix <> target

    {arg, arg_type, variables, fields} =
      if spec.target_type == "comment" do
        {"comment", "CommentPathInput",
         %{comment: %{article: spec.path, innerId: spec.comment_inner_id}},
         "reactionOutcome upvoteRevision emotionStatsRevision upvotesCount viewerHasUpvoted emotions { type count viewerHasReacted }"}
      else
        {"article", "ArticlePathInput", %{article: spec.path},
         "reactionOutcome articleStats { upvotesCount collectsCount emotionCounts { type count } interactionRevision } interactionState { viewerHasUpvoted viewerEmotion }"}
      end

    emotion_arg = if spec.type == "emotion", do: ", emotion: HEART", else: ""

    query =
      "mutation Change($#{arg}: #{arg_type}!, $commandId: ID!) { #{operation}(#{arg}: $#{arg}, commandId: $commandId#{emotion_arg}) { #{fields} } }"

    {operation, query, variables}
  end

  defp mixed_probes(deadline, specs, actor, index, rows, sustained?, role_metrics) do
    if System.monotonic_time(:millisecond) >= deadline do
      rows
    else
      spec = Enum.at(specs, rem(index, length(specs)))

      private =
        if spec.target_type == "comment" do
          {"query Read($article: ArticlePathInput!, $ids: [ID!]!) { commentViewerStates(article: $article, commentInnerIds: $ids) { viewerHasUpvoted publishedUpvotesCount publishedViewerHasUpvoted emotions { type viewerHasReacted publishedCount publishedViewerHasReacted } } }",
           %{article: spec.path, ids: [spec.comment_inner_id]}}
        else
          {@private, %{paths: [spec.path]}}
        end

      preview =
        {"query Preview($article: ArticlePathInput!, $comment: ID, $type: ReactionMemberPreviewType!, $emotion: EmotionType) { reactionMemberPreview(article: $article, commentInnerId: $comment, type: $type, emotion: $emotion) { previewRevision previewPending latestUsers { login } } }",
         %{
           article: spec.path,
           comment: Map.get(spec, :comment_inner_id),
           type: String.upcase(spec.type),
           emotion: if(spec.type == "emotion", do: "HEART", else: nil)
         }}

      public =
        {"query Public($community: String!, $thread: Thread!, $ids: [ID!]!) { articleStats(community: $community, thread: $thread, innerIds: $ids) { upvotesCount collectsCount interactionRevision emotionCounts { type count } } }",
         %{community: spec.path.community, thread: spec.path.thread, ids: [spec.path.innerId]}}

      start = System.monotonic_time(:microsecond)

      ok =
        Enum.all?([private, preview, public], fn {query, variables} ->
          conn =
            if query == elem(private, 0), do: simu_conn(:user, actor), else: simu_conn(:guest)

          result =
            post(conn, "/graphql", %{query: query, variables: variables}) |> json_response(200)

          not Map.has_key?(result, "errors")
        end)

      latency = System.monotonic_time(:microsecond) - start
      roles = pending_roles()
      ages = if sustained? and rem(index, 10) == 0, do: oldest_pending_ages(), else: nil
      role_snapshot = s2_role_snapshot(index, role_metrics)
      Process.sleep(250)

      mixed_probes(
        deadline,
        specs,
        actor,
        index + 1,
        [
          %{
            at: System.system_time(:millisecond),
            pending: Enum.sum(Map.values(roles)),
            roles: roles,
            oldest_pending_age_ms: ages,
            latency: latency,
            ok: ok
          }
          |> then(fn sample ->
            if System.get_env("INTERACTION_S2_ROLE_SERIES") == "1" do
              Map.put(sample, :role_snapshot, role_snapshot)
            else
              sample
            end
          end)
          | rows
        ],
        sustained?,
        role_metrics
      )
    end
  end

  # Cumulative values preserve the separate units of reliable events, Todo rows
  # and merged Progress generations. Sample every ten probes in dedicated
  # role-series windows to avoid charging each normal read for full aggregates.
  defp s2_role_snapshot(index, role_metrics) do
    if System.get_env("INTERACTION_S2_ROLE_SERIES") == "1" and rem(index, 10) == 0 do
      now = DateTime.utc_now()

      todos =
        Repo.all(
          from(t in ConsumerTodo,
            group_by: t.consumer,
            select: %{
              role: t.consumer,
              total: count(),
              delivered: filter(count(), t.status == :done),
              terminated: filter(count(), t.status == :terminated),
              latest_completion: max(t.completed_at),
              pending: filter(count(), t.status in [:pending, :claimed, :failed]),
              completed: filter(count(), t.status in [:done, :terminated]),
              claimed: filter(count(), t.status == :claimed),
              failed: filter(count(), t.status == :failed),
              oldest: filter(min(t.inserted_at), t.status in [:pending, :claimed, :failed])
            }
          )
        )

      progress =
        Repo.all(
          from(p in ConsumerProgress,
            group_by: p.consumer,
            select: %{
              role: p.consumer,
              requested: sum(p.requested),
              applied: sum(p.applied),
              max_generation_gap: max(p.requested - p.applied),
              pending_targets:
                filter(count(), p.status != :terminated and p.requested > p.applied),
              claimed: filter(count(), p.status == :claimed),
              failed: filter(count(), p.status == :failed),
              oldest:
                filter(
                  min(p.oldest_pending_at),
                  p.status != :terminated and p.requested > p.applied
                )
            }
          )
        )

      sources =
        Repo.one!(
          from(e in InteractionEvent,
            select: %{total: count(), dispatched: filter(count(), not e.wakeup_pending)}
          )
        )

      ages = fn rows ->
        Enum.map(rows, fn row ->
          Map.put(
            row,
            :oldest_age_ms,
            if(row.oldest, do: max(DateTime.diff(now, row.oldest, :millisecond), 0), else: nil)
          )
          |> Map.delete(:oldest)
        end)
      end

      %{
        sampled_at_ms: System.system_time(:millisecond),
        sources: sources,
        todos: ages.(todos),
        progress: ages.(progress),
        role_metrics: role_series_metrics(role_metrics)
      }
    end
  end

  # The production CTE returns the claimed rows; count nonempty claims from the
  # actual query result rather than inferring batch size from Oban job count.
  defp record_claim_batch(
         table,
         role,
         %{query: query, result: {:ok, %Postgrex.Result{num_rows: rows}}},
         increments
       )
       when rows > 0 do
    if String.starts_with?(query, "WITH \"selected_claims\"") do
      :ets.update_counter(
        table,
        {role, :claim_batch},
        increments,
        {{role, :claim_batch}, 0, 0, 0}
      )

      :ets.update_counter(
        table,
        {role, :claimed_rows},
        {2, rows},
        {{role, :claimed_rows}, 0, 0, 0}
      )
    end
  end

  defp record_claim_batch(_table, _role, _metadata, _increments), do: :ok

  defp role_series_metrics(table) do
    Map.new(
      :ets.tab2list(table)
      |> Enum.filter(fn {{_role, metric}, _, _, _} ->
        metric in [:sql, :job, :claim_batch, :claimed_rows]
      end),
      fn {{role, metric}, count, duration, queue} ->
        {"#{role}/#{metric}", %{count: count, duration_us: duration, queue_us: queue}}
      end
    )
  end

  defp oldest_pending_ages do
    now = DateTime.utc_now()

    queries = [
      source: {from(e in InteractionEvent, where: e.wakeup_pending), :occurred_at},
      todo:
        {from(t in ConsumerTodo, where: t.status in [:pending, :claimed, :failed]), :inserted_at},
      progress:
        {from(p in ConsumerProgress, where: p.status != :terminated and p.requested > p.applied),
         :oldest_pending_at},
      ticket_feedback: {CMS.Tickets.Model.InteractionIntent, :inserted_at}
    ]

    Map.new(queries, fn {role, {query, field}} ->
      oldest = Repo.aggregate(query, :min, field)
      {role, if(oldest, do: max(DateTime.diff(now, oldest, :millisecond), 0), else: nil)}
    end)
  end

  defp sustained_reconciliation(specs, mixed, actors, since) do
    alias Analysis.Model.InteractionAction
    article_ids = Enum.uniq([mixed.sentinel.article.id | Enum.map(specs, & &1.article_id)])
    actor_ids = Enum.uniq([mixed.sentinel.actor.id | Enum.map(actors, & &1.id)])

    events =
      from(e in InteractionEvent,
        where:
          e.article_ref in ^article_ids and e.identity_ref in ^actor_ids and
            e.occurred_at >= ^since
      )

    counts =
      Repo.all(
        from(t in ConsumerTodo,
          join: e in subquery(events),
          on: t.event_id == e.id,
          group_by: [t.consumer, t.status],
          select: {t.consumer, t.status, count(t.id)}
        )
      )

    analysis_missing =
      Repo.aggregate(
        from(e in events,
          left_join: a in InteractionAction,
          on: a.event_id == e.id,
          where: e.target_type == :article and is_nil(a.event_id)
        ),
        :count
      )

    %{
      window_started_at: since,
      sources: Repo.aggregate(events, :count),
      analysis_missing: analysis_missing,
      unfinished: Enum.sum(Map.values(pending_roles())),
      consumer_todos:
        Enum.map(counts, fn {consumer, status, count} ->
          %{consumer: consumer, status: status, count: count}
        end)
    }
  end

  defp matched_dimension?(spec) do
    alias CMS.Interactions.Projection.AsyncFacts
    alias CMS.Interactions.Model.MemberPreview
    dim = AsyncFacts.dimension(spec.target_type, spec.type, spec.emotion)
    facts = from(f in dim.fact, where: field(f, ^dim.field) == ^spec.target_id)
    count = Repo.aggregate(facts, :count)

    members =
      Repo.all(
        from(f in facts, order_by: [desc: f.inserted_at, desc: f.id], limit: 5, select: f.user_id)
      )

    selected =
      dynamic(
        [s],
        field(s, ^dim.field) == ^spec.target_id and s.type == ^spec.type and
          s.emotion == ^spec.emotion
      )

    published = Repo.one(from(s in ReactionStats, where: ^selected, select: s.count)) || 0
    preview = Repo.one(from(s in MemberPreview, where: ^selected, select: s.members)) || []
    count == published and members == preview
  end

  @doc false
  def role_event([:oban, :job, :start], _measurements, %{job: job}, _roles) do
    role = Map.get(job.args, "role", job.queue)
    Process.put(:interaction_a8_role, role)
  end

  def role_event([:oban, :job, event], measurements, %{job: job}, roles)
      when event in [:stop, :exception] do
    role = Map.get(job.args, "role", job.queue)

    :ets.update_counter(
      roles,
      {role, :job},
      [{2, 1}, {3, micros(measurements, :duration)}, {4, micros(measurements, :queue_time)}],
      {{role, :job}, 0, 0, 0}
    )

    Process.delete(:interaction_a8_role)
  end

  defp micros(measurements, key) do
    System.convert_time_unit(Map.get(measurements, key, 0), :native, :microsecond)
  end

  defp resource_snapshot({counters, roles}) do
    database =
      Repo.one!(
        from(d in "pg_stat_database",
          prefix: "pg_catalog",
          where: d.datname == fragment("current_database()"),
          select: %{
            commits: d.xact_commit,
            rollbacks: d.xact_rollback,
            blocks_read: d.blks_read,
            blocks_hit: d.blks_hit,
            inserted: d.tup_inserted,
            updated: d.tup_updated,
            deleted: d.tup_deleted,
            deadlocks: d.deadlocks,
            temp_bytes: d.temp_bytes,
            block_read_ms: fragment("?::bigint", d.blk_read_time),
            block_write_ms: fragment("?::bigint", d.blk_write_time)
          }
        )
      )

    bytes =
      Repo.one!(
        from(c in "pg_class",
          prefix: "pg_catalog",
          join: n in "pg_namespace",
          prefix: "pg_catalog",
          on: c.relnamespace == n.oid,
          where: n.nspname == "cms" and c.relkind == "r" and like(c.relname, "interaction_%"),
          select: fragment("COALESCE(SUM(pg_total_relation_size(?)), 0)::bigint", c.oid)
        )
      )

    sql =
      Map.new([foreground: 0, background: 4], fn {pool, offset} ->
        {pool,
         Map.new([count: 1, query_us: 2, queue_us: 3, decode_us: 4], fn {key, index} ->
           {key, :counters.get(counters, offset + index)}
         end)}
      end)

    statement_metrics = statement_metrics()

    %{
      role_metrics:
        Map.new(:ets.tab2list(roles), fn {{role, metric}, count, duration, queue} ->
          {"#{role}/#{metric}", %{count: count, duration_us: duration, queue_us: queue}}
        end),
      sql: sql,
      database: database,
      storage_bytes: bytes,
      beam_runtime_ms: elem(:erlang.statistics(:runtime), 0),
      statement_metrics: statement_metrics
    }
  end

  defp statement_metrics do
    registered =
      Repo.one(
        from(r in fragment("to_regclass('pg_stat_statements')"), select: fragment("?::text", r))
      )

    if registered do
      database =
        from(d in "pg_database",
          prefix: "pg_catalog",
          where: d.datname == fragment("current_database()"),
          select: d.oid
        )

      Repo.one(
        from(s in "pg_stat_statements",
          where: s.dbid == subquery(database),
          select: %{
            wal_bytes: fragment("COALESCE(SUM(?), 0)::bigint", s.wal_bytes),
            execution_ms: fragment("COALESCE(SUM(?), 0)::bigint", s.total_exec_time)
          }
        )
      )
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> nil
  end

  defp resource_delta(before, after_snapshot) do
    difference = fn left, right ->
      Map.new(right, fn {key, value} -> {key, value - Map.fetch!(left, key)} end)
    end

    %{
      sql:
        Map.new(after_snapshot.sql, fn {key, value} ->
          {key, difference.(before.sql[key], value)}
        end),
      role_metrics:
        Map.new(after_snapshot.role_metrics, fn {key, value} ->
          {key,
           difference.(
             Map.get(before.role_metrics, key, %{count: 0, duration_us: 0, queue_us: 0}),
             value
           )}
        end),
      database: difference.(before.database, after_snapshot.database),
      storage_bytes: after_snapshot.storage_bytes - before.storage_bytes,
      beam_runtime_ms: after_snapshot.beam_runtime_ms - before.beam_runtime_ms,
      statement_metrics:
        if(before.statement_metrics && after_snapshot.statement_metrics,
          do: difference.(before.statement_metrics, after_snapshot.statement_metrics),
          else: nil
        )
    }
  end

  defp pending_roles do
    sources =
      from(e in InteractionEvent,
        where: e.wakeup_pending,
        select: %{role: type(^"source", :string), amount: count()}
      )

    todos =
      from(t in ConsumerTodo,
        where: t.status in [:pending, :claimed, :failed],
        group_by: t.consumer,
        select: %{role: t.consumer, amount: count()}
      )

    progress =
      from(p in ConsumerProgress,
        where: p.status != :terminated and p.requested > p.applied,
        group_by: p.consumer,
        select: %{role: p.consumer, amount: count()}
      )

    ticket_feedback =
      from(i in CMS.Tickets.Model.InteractionIntent,
        select: %{role: type(^"ticket_feedback", :string), amount: count()}
      )

    pending = sources |> union_all(^todos) |> union_all(^progress) |> union_all(^ticket_feedback)

    Repo.all(
      from(p in subquery(pending),
        group_by: p.role,
        select: {p.role, fragment("SUM(?)::bigint", p.amount)}
      )
    )
    |> Map.new()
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
