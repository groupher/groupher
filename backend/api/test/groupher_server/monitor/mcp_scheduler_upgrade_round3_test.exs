defmodule GroupherServer.Test.Monitor.McpSchedulerUpgradeRound3Test do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.{Window, Model.Finding, Model.DetectorState}
  alias Monitor.Mcp.{Model.Call, ProducerHealth}

  setup do
    saved = Application.fetch_env(:groupher_server, ProducerHealth)
    req = Req.default_options()
    collector = :sys.get_state(Monitor.Collection)
    env = Application.fetch_env(:groupher_server, :monitor_environment)

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "job-coverage-" <> Ecto.UUID.generate()
    )

    Req.default_options(plug: {Req.Test, __MODULE__})
    Req.Test.set_req_test_to_shared()
    endpoint = "http://producer-health.test/" <> Ecto.UUID.generate()

    Application.put_env(:groupher_server, ProducerHealth,
      topology: :single_managed_worker,
      endpoint: endpoint
    )

    :ets.insert(
      :groupher_service_token_cache,
      {{endpoint, ["mcp:health:read"]}, "fixture-only", System.system_time(:second) + 3600}
    )

    on_exit(fn ->
      Req.default_options(req)
      :sys.replace_state(Monitor.Collection, fn _ -> collector end)
      :ets.delete(:groupher_service_token_cache, {endpoint, ["mcp:health:read"]})

      Enum.each([{ProducerHealth, saved}, {:monitor_environment, env}], fn {key, value} ->
        case value do
          {:ok, original} -> Application.put_env(:groupher_server, key, original)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end)

    :ok
  end

  test "Observer 10:00:17旧成功升级后只发布canonical闭窗，原人工证据不变" do
    {community, boundary, legacy, finding} = legacy_fixture(:global)
    latest = DateTime.add(boundary, 900)
    for _ <- 1..6, do: call(community.id, DateTime.add(boundary, 300), "next")
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(latest, 1))

    state =
      Repo.get_by!(DetectorState,
        scope_key: finding.scope_key,
        detector: "mcp_parameter_error",
        environment: Window.environment()
      )

    assert state.scheduler_until == latest
    assert state.completed_until == latest
    assert state.attempt_until == latest
    assert rem(DateTime.to_unix(state.completed_until), 900) == 0
    current = Repo.get!(Finding, finding.finding_id)
    assert current.status == "ignored"
    assert current.status_version == 7
    assert current.evidence_refs == finding.evidence_refs
    assert current.evidence_metadata == finding.evidence_metadata
    assert current.occurrences == finding.occurrences

    assert {:ok, %{entries: entries}} =
             Monitor.Findings.evidence(:global, finding.finding_id, %{})

    assert Enum.sort(Enum.map(entries, & &1.call_id)) == Enum.sort(finding.evidence_refs)
    assert DateTime.before?(legacy, latest)
  end

  test "下一对齐游标超过latest时不扫描未来、不抛异常、不改旧成功" do
    {_community, boundary, legacy, finding} = legacy_fixture(:community)
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(boundary, 100))

    state =
      Repo.get_by!(DetectorState,
        scope_key: finding.scope_key,
        detector: "mcp_parameter_error",
        environment: Window.environment()
      )

    assert state.completed_until == legacy
    assert state.attempt_sequence == 0
    assert Repo.get!(Finding, finding.finding_id) == finding
  end

  for mode <- [:completed, :attempt, :mixed] do
    test "旧对齐#{mode}进度缺cutoff时升级后真实Job不得比较nil或伪造历史" do
      {community, boundary, _legacy, finding} = legacy_fixture(:global, unquote(mode))
      for _ <- 1..6, do: call(community.id, DateTime.add(boundary, 300), "next")
      latest = DateTime.add(boundary, 900)
      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(latest, 1))

      state =
        Repo.get_by!(DetectorState,
          scope_key: "global",
          detector: "mcp_parameter_error",
          environment: Window.environment()
        )

      assert state.completed_until == latest
      assert state.scheduler_until == latest
      assert Repo.get!(Finding, finding.finding_id).evidence_refs == finding.evidence_refs
    end
  end

  defp legacy_fixture(scope_kind), do: legacy_fixture(scope_kind, false)

  defp legacy_fixture(scope_kind, missing_cutoff) do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    scope = if scope_kind == :global, do: :global, else: {:community, community.id}
    {:ok, identity} = Window.identity(scope)
    now = DateTime.utc_now(:second)
    boundary = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900 - 3600)
    legacy = if missing_cutoff, do: boundary, else: DateTime.add(boundary, 17)
    completed = if missing_cutoff == :attempt, do: DateTime.add(legacy, -900), else: legacy
    completed_cutoff = if missing_cutoff in [:completed, :mixed], do: nil, else: completed

    attempt =
      if missing_cutoff in [:attempt, :mixed],
        do: DateTime.add(legacy, if(missing_cutoff == :mixed, do: 900, else: 0)),
        else: nil

    attempt_cutoff = if missing_cutoff == :mixed, do: attempt, else: nil
    started = DateTime.add(boundary, -3600)
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
    Monitor.Collection.event(:mcp, :success, %{community_id: community.id})
    producer_id = Ecto.UUID.generate()

    Req.Test.stub(__MODULE__, fn conn ->
      observed = DateTime.utc_now()

      Req.Test.json(conn, %{
        "protocol_version" => 1,
        "producer_id" => producer_id,
        "state" => "healthy",
        "started_at" => DateTime.to_iso8601(started),
        "observed_at" => DateTime.to_iso8601(observed),
        "confirmed_until" => DateTime.to_iso8601(observed),
        "pending_count" => 0,
        "failed_count" => 0,
        "started_count" => 6,
        "acknowledged_count" => 6
      })
    end)

    migration(
      "20261218000200_rename_observer_to_monitor.exs",
      GroupherServer.Repo.Migrations.RenameObserverToMonitor,
      :down
    )

    refs =
      for _ <- 1..6,
          do: call(community.id, DateTime.add(boundary, -60), "legacy", "observer").call_id

    f =
      Repo.insert!(
        %Finding{
          environment: Window.environment(),
          scope_key: identity.scope_key,
          community_id: identity.community_id,
          source: "mcp",
          component: "community_analysis_pages",
          detector: "mcp_parameter_error",
          detector_version: 2,
          reason: "days:invalid_input",
          title: "old",
          active: true,
          status: "ignored",
          status_version: 7,
          disposition_at: DateTime.add(boundary, -30),
          disposition_release: "legacy",
          occurrences: 6,
          ratio_ppm: 1_000_000,
          metrics: %{
            "failure_stage" => "parameter",
            "failure_field" => "days",
            "error_code" => "invalid_input"
          },
          evidence_refs: refs,
          evidence_metadata: %{"mcp_release" => "legacy", "evidence_completeness" => "complete"},
          first_seen_at: DateTime.add(boundary, -60),
          last_seen_at: DateTime.add(boundary, -60),
          computed_at: legacy,
          window_from: DateTime.add(legacy, -86400),
          window_until: legacy,
          ingested_before: legacy
        },
        prefix: "observer"
      )

    Repo.insert!(
      %DetectorState{
        environment: Window.environment(),
        scope_key: identity.scope_key,
        community_id: identity.community_id,
        detector: "mcp_parameter_error",
        detector_version: 2,
        completed_from: DateTime.add(completed, -86400),
        completed_until: completed,
        completed_ingested_before: completed_cutoff,
        succeeded_at: completed,
        attempt_until: attempt,
        attempt_version: if(attempt, do: 2, else: nil),
        attempt_ingested_before: attempt_cutoff
      },
      prefix: "observer"
    )

    migration(
      "20261218000200_rename_observer_to_monitor.exs",
      GroupherServer.Repo.Migrations.RenameObserverToMonitor,
      :up
    )

    migration(
      "20261220000100_monitor_mcp_scheduler_cursor.exs",
      GroupherServer.Repo.Migrations.MonitorMcpSchedulerCursor,
      :up
    )

    migrated =
      Repo.get_by!(DetectorState,
        scope_key: identity.scope_key,
        environment: Window.environment(),
        detector: "mcp_parameter_error"
      )

    assert migrated.completed_until == completed
    assert migrated.completed_from == DateTime.add(completed, -86400)
    assert migrated.completed_ingested_before == completed_cutoff
    assert migrated.succeeded_at == completed
    assert migrated.attempt_until == attempt
    assert migrated.attempt_ingested_before == attempt_cutoff
    unless missing_cutoff, do: assert(migrated.scheduler_until == DateTime.add(boundary, 900))
    assert Repo.get!(Finding, f.finding_id).evidence_refs == refs
    {community, boundary, legacy, Repo.get!(Finding, f.finding_id)}
  end

  defp call(community_id, at, release, prefix \\ "monitor") do
    at = DateTime.from_unix!(DateTime.to_unix(at, :microsecond), :microsecond)

    Repo.insert!(
      %Call{
        call_id: Ecto.UUID.generate(),
        environment: Window.environment(),
        community_id: community_id,
        tool: "community_analysis_pages",
        occurred_at: at,
        inserted_at: at,
        result: "rejected",
        failure_stage: "parameter",
        failure_field: "days",
        error_code: "invalid_input",
        transport: "http",
        duration_ms: 1,
        mcp_release: release
      },
      prefix: prefix
    )
  end

  defp migration(file, module, operation) do
    unless Code.ensure_loaded?(module) do
      Code.require_file(Path.join([File.cwd!(), "priv/repo/migrations", file]))
    end

    {:ok, _} =
      Repo.transaction(fn ->
        Ecto.Migration.Runner.run(Repo, Repo.config(), 0, module, :forward, operation, operation,
          log: false
        )
      end)
  end
end
