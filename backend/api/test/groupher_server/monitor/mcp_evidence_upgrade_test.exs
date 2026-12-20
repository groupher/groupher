defmodule GroupherServer.Test.Monitor.McpEvidenceUpgradeTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.{Model.Finding, Model.DetectorState, McpParameterError}
  alias Monitor.Mcp.Model.Call

  test "Observer原始与复发样例迁移后保持历史数量并声明不完整，三种处置均适用" do
    migration(
      "20261218000200_rename_observer_to_monitor.exs",
      GroupherServer.Repo.Migrations.RenameObserverToMonitor,
      :down
    )

    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -60)
    call_at = DateTime.from_unix!(DateTime.to_unix(at, :microsecond), :microsecond)

    ids =
      for {status, active, status_version, complete} <- [
            {"open", true, 0, false},
            {"resolved", false, 3, false},
            {"ignored", true, 7, false},
            {"open", true, 0, true}
          ] do
        env = "upgrade-" <> Ecto.UUID.generate()
        ref = Ecto.UUID.generate()
        refs = if complete, do: Enum.map(1..6, fn _ -> Ecto.UUID.generate() end), else: [ref]
        occurrences = if complete, do: 6, else: 20
        recurrence_count = if complete, do: 6, else: 30
        marker = if complete, do: "complete", else: "incomplete"

        for member <- refs do
          Repo.insert!(
            %Call{
              call_id: member,
              environment: env,
              tool: "community_analysis_pages",
              occurred_at: call_at,
              inserted_at: call_at,
              result: "rejected",
              failure_stage: "parameter",
              failure_field: "days",
              error_code: "invalid_input",
              transport: "http",
              duration_ms: 1,
              mcp_release: "r2"
            },
            prefix: "observer"
          )
        end

        f =
          Repo.insert!(
            %Finding{
              environment: env,
              scope_key: "global",
              source: "mcp",
              component: "community_analysis_pages",
              detector: "mcp_parameter_error",
              detector_version: 1,
              reason: "days:invalid_input",
              title: "historical",
              status: status,
              active: active,
              status_version: status_version,
              occurrences: occurrences,
              ratio_ppm: 200_000,
              metrics: %{
                "failure_stage" => "parameter",
                "failure_field" => "days",
                "error_code" => "invalid_input"
              },
              evidence_refs: refs,
              evidence_metadata: %{},
              first_seen_at: at,
              last_seen_at: at,
              computed_at: at,
              window_from: DateTime.add(now, -300),
              window_until: now,
              ingested_before: now,
              recurrence_at: at,
              recurrence_release: "r2",
              recurrence_from: DateTime.add(now, -300),
              recurrence_until: now,
              recurrence_ingested_before: now,
              recurrence_snapshot: %{
                "occurrences" => recurrence_count,
                "evidence_refs" => refs,
                "metrics" => %{}
              }
            },
            prefix: "observer"
          )

        snapshot =
          f
          |> Map.take([:occurrences, :evidence_refs, :evidence_metadata, :recurrence_snapshot])
          |> Jason.encode!()
          |> Jason.decode!()

        Repo.insert!(
          %DetectorState{
            environment: env,
            scope_key: "global",
            detector: "mcp_parameter_error",
            detector_version: 1,
            group_state: %{"group" => %{"active" => active, "snapshot" => snapshot}},
            group_baseline: %{"group" => %{"active" => active, "snapshot" => snapshot}}
          },
          prefix: "observer"
        )

        {f.finding_id, env, refs, status, active, status_version, occurrences, recurrence_count,
         marker, complete}
      end

    migration(
      "20261218000200_rename_observer_to_monitor.exs",
      GroupherServer.Repo.Migrations.RenameObserverToMonitor,
      :up
    )

    migration(
      "20261219000100_monitor_mcp_evidence_completeness.exs",
      GroupherServer.Repo.Migrations.MonitorMcpEvidenceCompleteness,
      :up
    )

    previous = Application.fetch_env(:groupher_server, :monitor_environment)

    try do
      for {id, env, refs, status, active, status_version, occurrences, recurrence_count, marker,
           complete} <- ids do
        Application.put_env(:groupher_server, :monitor_environment, env)
        f = Repo.get!(Finding, id)
        assert f.status == status
        assert f.status_version == status_version
        assert f.active == active
        assert f.occurrences == occurrences
        assert f.evidence_refs == refs
        assert f.evidence_metadata["evidence_completeness"] == marker
        assert f.recurrence_snapshot["occurrences"] == recurrence_count
        assert f.recurrence_snapshot["evidence_completeness"] == marker

        state = Repo.get_by!(DetectorState, environment: env, detector: "mcp_parameter_error")

        for ledger <- [state.group_state, state.group_baseline] do
          snapshot = ledger["group"]["snapshot"]
          assert snapshot["occurrences"] == occurrences
          assert snapshot["evidence_refs"] == refs
          assert snapshot["evidence_metadata"]["evidence_completeness"] == marker
          assert snapshot["recurrence_snapshot"]["evidence_completeness"] == marker
        end

        for options <- [%{}, %{review: true}] do
          assert {:ok, page} = McpParameterError.evidence(:global, f, options)
          assert length(page.entries) == length(refs)
          assert page.evidence_complete == complete
        end
      end
    after
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, :monitor_environment, value)
        :error -> Application.delete_env(:groupher_server, :monitor_environment)
      end
    end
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
