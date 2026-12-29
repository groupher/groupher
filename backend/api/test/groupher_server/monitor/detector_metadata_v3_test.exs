defmodule GroupherServer.Test.Monitor.DetectorMetadataV3Test do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.Model.DetectorState

  test "任务成功但无样本时独立记录insufficient，不把成功执行当作正常检测" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    opts = %{from: DateTime.add(now, -900), until: now, coverage: fn _, _ -> {:ok, :pass} end}

    assert {:ok, %{result: :applied, findings: 0}} =
             Monitor.finding_scan({:community, community.id}, :api_server_error_rate, opts)

    state =
      Repo.get_by!(DetectorState,
        scope_key: "community:#{community.id}",
        detector: "api_server_error_rate"
      )

    assert state.attempt_status == "succeeded"
    assert state.evaluation_status == "insufficient"
    assert state.sample_count == 0
    assert state.completed_from == DateTime.add(now, -900)
    assert state.completed_until == now
  end

  test "Logs检测窗口的正常事件也计入实际样本，不能拿异常候选数当分母" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)

    for index <- 1..5 do
      assert {:ok, _} =
               Monitor.record_log(%{
                 community_id: community.id,
                 component: "command",
                 event: "command.completed",
                 outcome: "committed",
                 level: "info",
                 occurred_at: DateTime.add(now, -600 - index),
                 command_id: Ecto.UUID.generate(),
                 initiator_type: "user",
                 initiator_key: Integer.to_string(owner.id)
               })
    end

    assert {:ok, %{result: :applied, findings: 0}} =
             Monitor.finding_scan({:community, community.id}, :command_pending, %{
               from: DateTime.add(now, -3600),
               until: now,
               ingested_before: DateTime.add(now, 1),
               coverage: fn _, _ -> {:ok, :pass} end,
               receipt_outcomes: fn _, _ -> {:ok, %{}} end
             })

    state =
      Repo.get_by!(DetectorState,
        scope_key: "community:#{community.id}",
        detector: "command_pending"
      )

    assert state.attempt_status == "succeeded"
    assert state.evaluation_status == "valid"
    assert state.sample_count == 5

    # 有真实样本仍须证明采集覆盖；当前进程启动前的历史窗口不能被推断为完整。
    assert {:ok, %{result: :applied}} =
             Monitor.finding_scan({:community, community.id}, :command_pending, %{
               from: DateTime.add(now, -3600),
               until: now,
               ingested_before: DateTime.add(now, 2),
               receipt_outcomes: fn _, _ -> {:ok, %{}} end
             })

    unavailable = Repo.get!(DetectorState, state.id)
    assert unavailable.attempt_status == "succeeded"
    assert unavailable.evaluation_status == "unavailable"
    assert unavailable.sample_count == 5
  end

  test "采集或样本覆盖失败保留独立原因与旧成功，其他查询错误不改分类" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    base = DateTime.add(now, -1800)
    range = {:community, community.id}

    for _ <- 1..30 do
      Repo.insert!(%Monitor.API.Model.Request{
        request_id: Ecto.UUID.generate(),
        environment: Monitor.Findings.Window.environment(),
        community_id: community.id,
        occurred_at: DateTime.add(base, -100),
        completed_at: DateTime.add(base, -99),
        status: 503,
        duration_ms: 1,
        execution_status: "unknown",
        operation_type: "query.analysis_trends_overview"
      })
    end

    options = fn until ->
      %{
        from: DateTime.add(until, -900),
        until: until,
        ingested_before: now,
        coverage: fn _, _ -> {:ok, :pass} end
      }
    end

    assert {:ok, _} = Monitor.finding_scan(range, :api_server_error_rate, options.(base))

    assert {:ok, %{findings: 1}} =
             Monitor.finding_scan(
               range,
               :api_server_error_rate,
               options.(DateTime.add(base, 300))
             )

    finding =
      Repo.get_by!(Monitor.Findings.Model.Finding,
        community_id: community.id,
        detector: "api_server_error_rate"
      )

    before =
      Repo.get_by!(DetectorState, community_id: community.id, detector: "api_server_error_rate")

    assert finding.active
    assert before.evaluation_status == "valid"

    # 无活动/覆盖晚于实际窗口的真实Collector读数必须形成采集资格失败。
    assert {:error, :api_collection_unavailable} =
             Monitor.finding_scan(
               range,
               :api_server_error_rate,
               Map.delete(options.(DateTime.add(base, 600)), :coverage)
             )

    assert_failed_preserves(before, finding, "collection_unavailable")

    # 已预留但尚未完成的真实请求构成样本缺口，不能被source资格注入掩盖。
    Repo.insert!(%Monitor.API.Model.Request{
      request_id: Ecto.UUID.generate(),
      environment: Monitor.Findings.Window.environment(),
      community_id: community.id,
      occurred_at: DateTime.add(base, 850)
    })

    assert {:error, :api_sample_coverage_incomplete} =
             Monitor.finding_scan(
               range,
               :api_server_error_rate,
               options.(DateTime.add(base, 900))
             )

    assert_failed_preserves(before, finding, "sample_coverage_incomplete")

    assert {:error, :database_unavailable} =
             Monitor.finding_scan(
               range,
               :api_server_error_rate,
               Map.put(options.(DateTime.add(base, 1200)), :coverage, fn _, _ ->
                 {:error, :database_unavailable}
               end)
             )

    assert_failed_preserves(before, finding, "query_failed")
  end

  defp assert_failed_preserves(before, finding, reason) do
    state = Repo.get!(DetectorState, before.id)
    assert state.attempt_status == "failed"
    assert state.attempt_reason == reason

    assert Map.take(state, [
             :completed_from,
             :completed_until,
             :completed_ingested_before,
             :succeeded_at,
             :detector_version,
             :evaluation_status,
             :sample_count,
             :group_state
           ]) ==
             Map.take(before, [
               :completed_from,
               :completed_until,
               :completed_ingested_before,
               :succeeded_at,
               :detector_version,
               :evaluation_status,
               :sample_count,
               :group_state
             ])

    assert Repo.get!(Monitor.Findings.Model.Finding, finding.finding_id) == finding
  end
end
