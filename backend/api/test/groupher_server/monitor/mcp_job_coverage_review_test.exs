defmodule GroupherServer.Test.Monitor.McpJobCoverageReviewTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.Monitor
  alias Monitor.Findings.Window
  alias Monitor.Findings.Model.Finding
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

  for {age, expected} <- [{1900, 2}, {1000, 1}, {300, 0}] do
    test "真实MCP Job按当前/基线窗口分别核验覆盖，启动年龄#{age}" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      now = DateTime.utc_now(:second)
      until = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
      started = DateTime.add(until, -unquote(age))
      :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
      Monitor.Collection.event(:mcp, :success, %{community_id: community.id})

      Req.Test.stub(__MODULE__, fn conn ->
        observed = DateTime.utc_now()

        Req.Test.json(conn, %{
          "protocol_version" => 1,
          "producer_id" => Ecto.UUID.generate(),
          "state" => "healthy",
          "started_at" => DateTime.to_iso8601(started),
          "observed_at" => DateTime.to_iso8601(observed),
          "confirmed_until" => DateTime.to_iso8601(observed),
          "pending_count" => 0,
          "failed_count" => 0,
          "started_count" => 1,
          "acknowledged_count" => 1
        })
      end)

      for _ <- 1..30, do: call(community.id, DateTime.add(until, -1000), "success", nil)
      for _ <- 1..20, do: call(community.id, DateTime.add(until, -100), "success", nil)

      for _ <- 1..10,
          do: call(community.id, DateTime.add(until, -100), "rejected", "authorization")

      for _ <- 1..6, do: call(community.id, DateTime.add(until, -100), "rejected", "parameter")
      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform(%Oban.Job{})

      findings =
        Repo.all(
          from(f in Finding,
            where:
              f.community_id == ^community.id and f.environment == ^Window.environment() and
                f.active
          )
        )

      assert length(findings) == unquote(expected)
    end
  end

  for state <- [:healthy, :pending] do
    @initial_state state
    test "后续真实Job补算原不足窗口再推进，初始水位#{state}" do
      late_job(@initial_state)
    end
  end

  test "无Finding且调用滑出一天发现窗的社区仍由原State有界追平" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    latest = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
    stop = DateTime.add(latest, -26 * 3600)
    started = DateTime.add(stop, -2000)
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
    Monitor.Collection.event(:mcp, :success, %{community_id: community.id})

    Req.Test.stub(__MODULE__, fn conn ->
      observed = DateTime.utc_now()

      Req.Test.json(conn, %{
        "protocol_version" => 1,
        "producer_id" => Ecto.UUID.generate(),
        "state" => "healthy",
        "started_at" => DateTime.to_iso8601(started),
        "observed_at" => DateTime.to_iso8601(observed),
        "confirmed_until" => DateTime.to_iso8601(observed),
        "pending_count" => 0,
        "failed_count" => 0,
        "started_count" => 4,
        "acknowledged_count" => 4
      })
    end)

    for _ <- 1..4, do: call(community.id, DateTime.add(stop, -100), "rejected", "parameter")
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(stop, 1))
    refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))
    # 真实当前Cron不能从最近一天的Calls或Findings找到此社区。
    assert {:ok, _} =
             profile_job("four_window_catchup", fn ->
               GroupherServer.Jobs.McpFindings.perform(%Oban.Job{})
             end)

    state =
      Repo.get_by!(Monitor.Findings.Model.DetectorState,
        community_id: community.id,
        detector: "mcp_parameter_error"
      )

    assert state.completed_until == DateTime.add(stop, 2700)
    refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))
  end

  for reason <- [:collection_failed, :attribution_unavailable, :health_history_truncated] do
    @failure_reason reason
    test "历史#{reason}不pin后续窗口，未知新窗口仍停住，恢复后W2命中W3保留" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      now = DateTime.utc_now(:second)
      w3 = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
      w1 = DateTime.add(w3, -1800)
      w2 = DateTime.add(w1, 900)
      started = DateTime.add(w1, -2000)
      :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
      Monitor.Collection.event(:mcp, :success, %{community_id: community.id})
      key = make_ref()
      Process.put(key, :healthy)
      stub_schedule_producer(started, key, DateTime.add(w1, 1), 7)
      call(community.id, DateTime.add(w1, -100), "success", nil)
      for _ <- 1..6, do: call(community.id, DateTime.add(w2, -100), "rejected", "parameter")

      metadata = %{
        source: :mcp,
        result: :failure,
        reason: :mcp_write_failed,
        environment: Window.environment(),
        community_id: community.id
      }

      case @failure_reason do
        :collection_failed ->
          GenServer.cast(Monitor.Collection, {:event, metadata, DateTime.add(w1, -10)})

        :attribution_unavailable ->
          metadata =
            metadata |> Map.delete(:community_id) |> Map.put(:unattributed_target_failure, true)

          GenServer.cast(Monitor.Collection, {:event, metadata, DateTime.add(w1, -10)})

        :health_history_truncated ->
          for n <- 1..300,
              do:
                GenServer.cast(Monitor.Collection, {:event, metadata, DateTime.add(w1, -450 + n)})
      end

      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w1, 1))
      Process.put(key, :pending)
      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w3, 1))

      state =
        Repo.get_by!(Monitor.Findings.Model.DetectorState,
          community_id: community.id,
          detector: "mcp_parameter_error"
        )

      # W1只能保持unavailable，但W2仍受生产者pending保护，不能直接推进W3。
      assert state.completed_until == w2
      assert state.evaluation_status == "unavailable"
      refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))
      Process.put(key, :healthy)
      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w3, 2))
      finding = Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error")
      assert finding.active
      assert finding.occurrences == 6

      assert {:ok, %{entries: entries}} =
               Monitor.Findings.evidence({:community, community.id}, finding.finding_id, %{})

      assert length(entries) == 6

      state =
        Repo.get_by!(Monitor.Findings.Model.DetectorState,
          community_id: community.id,
          detector: "mcp_parameter_error"
        )

      assert state.completed_until == w3
      Process.delete(key)
    end
  end

  for delay <- [900, 26 * 3600] do
    @discovery_delay delay
    test "新社区零可见调用后全批6条迟到#{delay}秒，真实Job仍补算原窗" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      now = DateTime.utc_now(:second)
      w2 = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
      w1 = DateTime.add(w2, -@discovery_delay)
      started = DateTime.add(w1, -2000)
      :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
      key = make_ref()
      Process.put(key, :pending)
      stub_schedule_producer(started, key, DateTime.add(w1, -1))
      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w1, 1))

      refute Repo.exists?(
               from(s in Monitor.Findings.Model.DetectorState,
                 where: s.community_id == ^community.id
               )
             )

      for _ <- 1..6, do: call(community.id, DateTime.add(w1, -100), "rejected", "parameter")
      Monitor.Collection.event(:mcp, :success, %{community_id: community.id})
      Process.put(key, :healthy)
      assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w2, 1))
      finding = Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error")
      assert finding.active
      assert finding.occurrences == 6

      assert {:ok, %{entries: entries}} =
               Monitor.Findings.evidence({:community, community.id}, finding.finding_id, %{})

      assert length(entries) == 6

      global =
        Repo.get_by!(Finding,
          scope_key: "global",
          environment: Window.environment(),
          detector: "mcp_parameter_error"
        )

      assert global.occurrences == finding.occurrences
      assert Enum.sort(global.evidence_refs) == Enum.sort(finding.evidence_refs)

      assert {:ok, %{entries: global_entries}} =
               Monitor.Findings.evidence(:global, global.finding_id, %{})

      assert Enum.sort(Enum.map(global_entries, & &1.call_id)) ==
               Enum.sort(Enum.map(entries, & &1.call_id))

      Process.delete(key)
    end
  end

  test "已有调度游标后非Job公开scan推进，后续Job仍能继续而非永久stale" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    w3 = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
    w1 = DateTime.add(w3, -1800)
    w2 = DateTime.add(w3, -900)
    started = DateTime.add(w1, -2000)
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
    Monitor.Collection.event(:mcp, :success, %{community_id: community.id})
    key = make_ref()
    Process.put(key, :healthy)
    stub_schedule_producer(started, key, DateTime.add(w1, -1))
    call(community.id, DateTime.add(w1, -100), "success", nil)
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w1, 1))

    assert {:ok, _} =
             Monitor.finding_scan({:community, community.id}, :mcp_parameter_error, %{
               from: w1,
               until: w2,
               ingested_before: DateTime.add(w2, 1)
             })

    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(w3, 1))

    state =
      Repo.get_by!(Monitor.Findings.Model.DetectorState,
        community_id: community.id,
        detector: "mcp_parameter_error"
      )

    assert state.completed_until == w3
    assert state.scheduler_until == w3
    Process.delete(key)
  end

  defp stub_schedule_producer(started, key, pending_until, total \\ 6) do
    Req.Test.stub(__MODULE__, fn conn ->
      pending = Process.get(key) == :pending
      observed = DateTime.utc_now()

      Req.Test.json(conn, %{
        "protocol_version" => 1,
        "producer_id" => Ecto.UUID.generate(),
        "state" => if(pending, do: "pending", else: "healthy"),
        "started_at" => DateTime.to_iso8601(started),
        "observed_at" => DateTime.to_iso8601(observed),
        "confirmed_until" => DateTime.to_iso8601(if(pending, do: pending_until, else: observed)),
        "pending_count" => if(pending, do: 6, else: 0),
        "failed_count" => 0,
        "started_count" => total,
        "acknowledged_count" => if(pending, do: total - 6, else: total)
      })
    end)
  end

  defp late_job(initial) do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    now = DateTime.utc_now(:second)
    stop = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
    started = DateTime.add(stop, -2000)
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
    Monitor.Collection.event(:mcp, :success, %{community_id: community.id})
    key = make_ref()
    Process.put(key, initial)

    Req.Test.stub(__MODULE__, fn conn ->
      pending = Process.get(key) != :healthy
      observed = DateTime.utc_now()

      Req.Test.json(conn, %{
        "protocol_version" => 1,
        "producer_id" => Ecto.UUID.generate(),
        "state" => if(pending, do: "pending", else: "healthy"),
        "started_at" => DateTime.to_iso8601(started),
        "observed_at" => DateTime.to_iso8601(observed),
        "confirmed_until" =>
          DateTime.to_iso8601(if(pending, do: DateTime.add(stop, -1), else: observed)),
        "pending_count" => if(pending, do: 1, else: 0),
        "failed_count" => 0,
        "started_count" => 6,
        "acknowledged_count" => if(pending, do: 5, else: 6)
      })
    end)

    for _ <- 1..4, do: call(community.id, DateTime.add(stop, -100), "rejected", "parameter")
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(stop, 1))
    refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))
    for _ <- 1..2, do: call(community.id, DateTime.add(stop, -100), "rejected", "parameter")
    # 下一次Cron已跨到新闭窗；生产者仍pending时不得越过旧窗。
    Process.put(key, :pending)
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(stop, 901))

    state =
      Repo.get_by!(Monitor.Findings.Model.DetectorState,
        community_id: community.id,
        detector: "mcp_parameter_error"
      )

    assert state.completed_until == stop
    Process.put(key, :healthy)

    assert {:ok, _} =
             profile_job("original_window_revision_#{initial}", fn ->
               GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(stop, 902))
             end)

    finding = Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error")
    assert finding.occurrences == 6
    assert length(finding.evidence_refs) == 6

    assert {:ok, %{entries: evidence}} =
             Monitor.Findings.evidence({:community, community.id}, finding.finding_id, %{})

    assert length(evidence) == 6
    # Collector重启已无法证明旧窗时，明确unavailable而不永久阻塞后续窗。
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: DateTime.add(stop, 1)})
    assert {:ok, _} = GroupherServer.Jobs.McpFindings.perform_at(DateTime.add(stop, 1802))

    resumed =
      Repo.get_by!(Monitor.Findings.Model.DetectorState,
        community_id: community.id,
        detector: "mcp_parameter_error"
      )

    assert resumed.completed_until == DateTime.add(stop, 1800)
    assert Repo.get!(Finding, finding.finding_id).active
    Process.delete(key)
  end

  defp profile_job(label, run) do
    id = make_ref()

    :ok =
      :telemetry.attach(
        id,
        Repo.config()[:telemetry_prefix] ++ [:query],
        &__MODULE__.capture_job_query/4,
        {self(), id}
      )

    try do
      {elapsed, result} = :timer.tc(run)
      samples = job_samples(id, [])

      IO.puts(
        "R2_MCP_JOB_SQL " <>
          Jason.encode!(%{
            scenario: label,
            job_total_us: elapsed,
            sql_count: length(samples),
            sql_query_us: Enum.sum(Enum.map(samples, & &1.query_us)),
            sql_total_us: Enum.sum(Enum.map(samples, & &1.total_us)),
            sql_queue_us: Enum.sum(Enum.map(samples, & &1.queue_us)),
            operations: Enum.frequencies_by(samples, & &1.operation)
          })
      )

      result
    after
      :telemetry.detach(id)
    end
  end

  def capture_job_query(_, timing, metadata, {owner, id}) when self() == owner do
    query = to_string(metadata.query) |> String.trim_leading()
    operation = query |> String.split(~r/\s+/, parts: 2) |> hd() |> String.upcase()

    to_us = fn key ->
      System.convert_time_unit(Map.get(timing, key) || 0, :native, :microsecond)
    end

    send(
      owner,
      {id,
       %{
         operation: operation,
         query_us: to_us.(:query_time),
         total_us: to_us.(:total_time),
         queue_us: to_us.(:queue_time)
       }}
    )
  end

  def capture_job_query(_, _, _, _), do: :ok

  defp job_samples(id, acc) do
    receive do
      {^id, sample} -> job_samples(id, [sample | acc])
    after
      0 -> acc
    end
  end

  defp call(community, at, result, stage) do
    at = DateTime.from_unix!(DateTime.to_unix(at, :microsecond), :microsecond)

    Repo.insert!(%Call{
      call_id: Ecto.UUID.generate(),
      environment: Window.environment(),
      community_id: community,
      tool: "community_analysis_pages",
      result: result,
      transport: "http",
      failure_stage: stage,
      failure_field: if(stage == "parameter", do: "arguments"),
      error_code: if(stage == "parameter", do: "invalid_input"),
      occurred_at: at,
      inserted_at: at,
      duration_ms: 1
    })
  end
end
