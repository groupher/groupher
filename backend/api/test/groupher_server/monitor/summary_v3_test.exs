defmodule GroupherServer.Test.Monitor.SummaryV3Test do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{Auth, Monitor, Passport}
  alias Monitor.Findings.{Model.Finding, Model.DetectorState}

  defp manager do
    {:ok, user} = db_insert(:user)

    %Passport.Model.GlobalPassport{}
    |> Passport.Model.GlobalPassport.changeset(%{
      user_id: user.id,
      is_root: true,
      permissions: %{}
    })
    |> Repo.insert!()

    {:ok, facts} = Passport.global_scope(user)
    {%Auth.Actor{user: user}, facts}
  end

  test "来源摘要的active总数不套运行窗口，最近发现有界且不暴露私有证据" do
    {actor, facts} = manager()
    now = DateTime.utc_now(:second)

    {:ok, before} =
      Monitor.Summary.read(:global, "logs", actor, facts, %{
        from: DateTime.add(now, -300),
        until: now
      })

    for n <- 1..5 do
      Repo.insert!(%Finding{
        finding_id: Ecto.UUID.generate(),
        environment: Monitor.Findings.Window.environment(),
        scope_key: "global",
        detector: "summary-#{Ecto.UUID.generate()}-#{n}",
        detector_version: 1,
        source: "logs",
        component: "command",
        reason: "summary",
        title: "问题",
        active: true,
        status: "open",
        status_version: 0,
        occurrences: 1,
        ratio_ppm: 0,
        metrics: %{},
        evidence_refs: [Ecto.UUID.generate()],
        evidence_metadata: %{},
        first_seen_at: DateTime.add(now, -86400),
        last_seen_at: DateTime.add(now, -86400),
        window_from: DateTime.add(now, -86700),
        window_until: DateTime.add(now, -86400),
        ingested_before: DateTime.add(now, -86400),
        created_at: now,
        computed_at: now
      })
    end

    assert {:ok, summary} =
             profile(fn ->
               Monitor.Summary.read(:global, "logs", actor, facts, %{
                 from: DateTime.add(now, -300),
                 until: now
               })
             end)

    assert summary.active_total == before.active_total + 5
    assert length(summary.recent_findings) == 3
    assert summary.runtime.total == before.runtime.total
    refute Map.has_key?(hd(summary.recent_findings), :evidence_refs)

    for row <- summary.recent_findings do
      assert {:ok, detail} = Monitor.Findings.detail(:global, row.finding_id)
      assert row.snapshot_token == detail.snapshot_token
      refute Map.has_key?(row, :recurrence_snapshot)
      refute Map.has_key?(row, :evidence_metadata)
    end

    assert Enum.any?(summary.detector_runs, &(&1.detector == "command_pending"))
  end

  test "停调度后成功结果按窗口过期，迟重试成功时间不续期" do
    {actor, facts} = manager()
    now = DateTime.utc_now(:second)

    Repo.insert!(%DetectorState{
      environment: Monitor.Findings.Window.environment(),
      scope_key: "global",
      detector: "command_pending",
      detector_version: 1,
      attempt_status: "succeeded",
      completed_until: DateTime.add(now, -1000),
      succeeded_at: now,
      evaluation_status: "valid",
      sample_count: 10
    })

    assert {:ok, runs} = Monitor.Findings.Runs.read(:global, "logs", {actor, facts})
    run = Enum.find(runs, &(&1.detector == "command_pending"))
    assert run.attempt_status == "succeeded"
    assert run.evaluation_status == "stale"
    assert run.succeeded_at == now
  end

  test "旧成功新鲜度独立于正在运行、失败和执行超期" do
    {actor, facts} = manager()
    now = DateTime.utc_now(:second)

    for {status, offset} <- [{"running", 120}, {"failed", 120}, {"running", -1}] do
      import Ecto.Query

      Repo.delete_all(
        from(s in DetectorState,
          where:
            s.environment == ^Monitor.Findings.Window.environment() and s.scope_key == "global" and
              s.detector == "command_pending"
        )
      )

      Repo.insert!(%DetectorState{
        environment: Monitor.Findings.Window.environment(),
        scope_key: "global",
        detector: "command_pending",
        detector_version: 1,
        attempt_status: status,
        attempt_deadline: DateTime.add(now, offset),
        completed_until: DateTime.add(now, -1000),
        succeeded_at: DateTime.add(now, -1000),
        evaluation_status: "valid",
        sample_count: 10
      })

      assert {:ok, runs} = Monitor.Findings.Runs.read(:global, "logs", {actor, facts})
      run = Enum.find(runs, &(&1.detector == "command_pending"))

      assert run.attempt_status ==
               if(status == "running" and offset < 0, do: "expired", else: status)

      assert run.evaluation_status == "stale"
    end
  end

  test "运行失败保留上次成功有效性，无流量成功有独立不足状态，过期无需清理才可见" do
    {actor, facts} = manager()
    now = DateTime.utc_now(:second)

    Repo.insert!(%DetectorState{
      environment: Monitor.Findings.Window.environment(),
      scope_key: "global",
      detector: "command_pending",
      detector_version: 1,
      attempt_id: Ecto.UUID.generate(),
      attempt_sequence: 2,
      attempt_status: "running",
      attempt_version: 1,
      attempt_deadline: DateTime.add(now, -1),
      attempt_started_at: DateTime.add(now, -121),
      completed_until: DateTime.add(now, -300),
      completed_ingested_before: DateTime.add(now, -300),
      evaluation_status: "insufficient",
      sample_count: 0,
      succeeded_at: DateTime.add(now, -300)
    })

    assert {:ok, runs} = Monitor.Findings.Runs.read(:global, "logs", {actor, facts})
    run = Enum.find(runs, &(&1.detector == "command_pending"))
    assert run.attempt_status == "expired"
    assert run.evaluation_status == "insufficient"
    assert run.sample_count == 0
    assert run.completed_until == DateTime.add(now, -300)

    assert {:error, :permission_denied} =
             Monitor.Findings.Runs.read(:global, "logs", {%Auth.Actor{user: nil}, facts})
  end

  test "Logs写入失败通过独立Collection信号报告，不要求监控行成功写入" do
    {:ok, user} = db_insert(:user)
    {:ok, community} = mock_community(user)
    assert {:error, _} = Monitor.record_log(%{community_id: community.id})
    assert {:ok, state} = Monitor.Collection.snapshot(:logs, {:community, community.id})
    assert state.activity >= 1
    assert state.failed >= 1
    assert state.failures.write_failed >= 1
  end

  defp profile(run) do
    id = make_ref()

    :ok =
      :telemetry.attach(
        id,
        Repo.config()[:telemetry_prefix] ++ [:query],
        &__MODULE__.capture/4,
        {self(), id}
      )

    try do
      {elapsed, result} = :timer.tc(run)
      samples = collect(id, [])

      IO.puts(
        "SUMMARY_SQL total_us=#{elapsed} count=#{length(samples)} queries=#{inspect(samples)}"
      )

      result
    after
      :telemetry.detach(id)
    end
  end

  def capture(_, timing, %{query: query}, {owner, id}) when self() == owner do
    send(
      owner,
      {id,
       {String.slice(query, 0, 100),
        System.convert_time_unit(timing.query_time, :native, :microsecond)}}
    )
  end

  def capture(_, _, _, _), do: :ok

  defp collect(id, samples) do
    receive do
      {^id, sample} -> collect(id, [sample | samples])
    after
      0 -> Enum.reverse(samples)
    end
  end
end
