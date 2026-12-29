defmodule GroupherServer.Test.Monitor.ApiDetectorTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Monitor
  alias Monitor.Findings.{ApiRules, ApiQuery, Window}
  alias Monitor.API.Model.Request

  test "四规则阈值两侧、恢复中间区间和最低样本独立" do
    for type <- [:server, :execution, :authorization, :slow] do
      {trigger, recovery} = ApiRules.thresholds(type)
      assert ApiRules.outcome(type, trigger, 1_000_000) == :hit
      assert ApiRules.outcome(type, trigger - 1, 1_000_000) == :hold
      assert ApiRules.outcome(type, recovery, 1_000_000) == :recovered
      assert ApiRules.outcome(type, recovery + 1, 1_000_000) == :hold
      assert ApiRules.outcome(type, 29, 29) == :insufficient
    end
  end

  test "真实完成截止、5xx执行排除和操作类别有界" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -60)

    for n <- 1..40 do
      Repo.insert!(%Request{
        id: Ecto.UUID.generate(),
        request_id: Ecto.UUID.generate(),
        environment: Window.environment(),
        community_id: community.id,
        occurred_at: at,
        completed_at: at,
        status: if(n <= 8, do: 503, else: 200),
        execution_status: if(n <= 8, do: "failed", else: "succeeded"),
        duration_ms: 100,
        operation_type: "query.analysis_trends_overview"
      })
    end

    {:ok, window} =
      Window.new({:community, community.id}, %{from: DateTime.add(now, -900), until: now})

    opts = %{coverage: fn _, _ -> {:ok, :pass} end}

    assert {:ok, %{groups: [%{outcome: :hit, candidate: candidate}]}} =
             ApiQuery.detect(window, :server, opts)

    assert Enum.all?(candidate.evidence_metadata, fn {_, saved} ->
             match?({:ok, _, _}, DateTime.from_iso8601(saved["detected_at"] || ""))
           end)

    assert candidate.occurrences == 8
    assert length(candidate.evidence_refs) == 8
    assert candidate.metrics["sample_count"] == 40

    assert {:ok, %{groups: [%{outcome: :recovered, sample_count: 32}]}} =
             ApiQuery.detect(window, :execution, opts)

    # 未完成、历史未知完成时间、截止后完成均不得改变该快照。
    for completed <- [nil, DateTime.add(now, 1)] do
      Repo.insert!(%Request{
        request_id: Ecto.UUID.generate(),
        environment: Window.environment(),
        community_id: community.id,
        occurred_at: at,
        completed_at: completed,
        status: 500,
        execution_status: "failed",
        duration_ms: 100
      })
    end

    assert {:error, :api_sample_coverage_incomplete} = ApiQuery.detect(window, :server, opts)

    assert "query.analysis_trends_overview" in ApiRules.operations()
    assert "mixed" in ApiRules.operations()
    refute "query.unknown" in ApiRules.operations()
  end

  test "字段拒绝不混入认证拒绝，慢阈值严格大于且未知操作不增组" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -60)

    for n <- 1..30 do
      Repo.insert!(%Monitor.Access.Model.Event{
        environment: Window.environment(),
        community_id: community.id,
        request_id: Ecto.UUID.generate(),
        mode: :api,
        type: :manual,
        credential_id: 9001,
        transport: :http,
        stage: "field_authorization",
        action: "analysis.web.read",
        result: if(n <= 6, do: "deny", else: "allow"),
        inserted_at: at
      })

      Repo.insert!(%Request{
        request_id: Ecto.UUID.generate(),
        environment: Window.environment(),
        community_id: community.id,
        occurred_at: at,
        completed_at: at,
        status: 200,
        duration_ms: if(n <= 8, do: 1001, else: 1000),
        operation_type: "mixed"
      })
    end

    for _ <- 1..900 do
      Repo.insert!(%Monitor.Access.Model.Event{
        environment: Window.environment(),
        request_id: Ecto.UUID.generate(),
        mode: :api,
        stage: "credential_authentication",
        result: "deny",
        inserted_at: at
      })
    end

    {:ok, window} =
      Window.new({:community, community.id}, %{from: DateTime.add(now, -900), until: now})

    opts = %{coverage: fn _, _ -> {:ok, :pass} end}

    assert {:ok, %{groups: [%{outcome: :hit, candidate: auth}]}} =
             ApiQuery.detect(window, :authorization, opts)

    assert auth.occurrences == 6
    assert auth.metrics["sample_count"] == 30
    assert Enum.all?(auth.evidence_refs, &match?({:ok, _}, Ecto.UUID.cast(&1)))

    assert {:ok, %{groups: [%{outcome: :hit, candidate: slow}]}} =
             ApiQuery.detect(window, :slow, opts)

    assert slow.occurrences == 8
    assert slow.metrics["sample_count"] == 30
  end

  test "证据只读取已发布引用，后续迟到行不混入，另一社区不能读取" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, other} = mock_community(owner)
    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -60)

    for n <- 1..30 do
      Repo.insert!(%Request{
        request_id: Ecto.UUID.generate(),
        environment: Window.environment(),
        community_id: community.id,
        occurred_at: at,
        completed_at: at,
        status: if(n <= 6, do: 503, else: 200),
        duration_ms: 1
      })
    end

    {:ok, window} =
      Window.new({:community, community.id}, %{from: DateTime.add(now, -900), until: now})

    assert {:ok, %{groups: [%{candidate: candidate}]}} =
             ApiQuery.detect(window, :server, %{coverage: fn _, _ -> {:ok, :pass} end})

    finding =
      struct!(
        Monitor.Findings.Model.Finding,
        Map.merge(candidate, %{
          finding_id: Ecto.UUID.generate(),
          detector_version: 1,
          computed_at: now,
          window_from: window.from,
          window_until: window.until,
          ingested_before: window.ingested_before
        })
      )

    Repo.insert!(%Request{
      request_id: Ecto.UUID.generate(),
      environment: Window.environment(),
      community_id: community.id,
      occurred_at: at,
      completed_at: at,
      status: 503,
      duration_ms: 1
    })

    assert {:ok, %{entries: entries, evidence_expired: false}} =
             ApiQuery.evidence(window.scope, finding, %{})

    assert length(entries) == 6

    persisted = %{
      finding
      | computed_at: DateTime.add(now, 600),
        evidence_metadata: finding.evidence_metadata |> Jason.encode!() |> Jason.decode!()
    }

    assert {:ok, %{entries: [entry | _]}} = ApiQuery.evidence(window.scope, persisted, %{})
    assert entry.detected_record.status == 503
    assert entry.detected_record.record_type == :requests
    assert %DateTime{} = entry.detected_record.occurred_at
    saved_time = persisted.evidence_metadata |> Map.values() |> hd() |> Map.fetch!("detected_at")
    assert DateTime.to_iso8601(entry.detected_at) == saved_time
    assert DateTime.before?(entry.detected_at, persisted.computed_at)
    assert %DateTime{} = entry.rechecked_at
    assert {:ok, %{entries: []}} = ApiQuery.evidence({:community, other.id}, finding, %{})
  end
end
