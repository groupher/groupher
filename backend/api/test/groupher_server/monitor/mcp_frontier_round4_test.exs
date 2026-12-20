defmodule GroupherServer.Test.Monitor.McpFrontierRound4Test do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{Jobs, Monitor}
  alias Jobs.McpFindings
  alias Monitor.Findings.Window
  alias Monitor.Findings.Model.{Finding, DetectorState}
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

  for delay <- [900, 3600] do
    @delay delay
    test "P1-01 初次可见W2不能越过仍在途的W1，乱序跨度#{delay}秒" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      {:ok, other} = mock_community(owner)
      latest = closed_now()
      w1 = DateTime.add(latest, -@delay)
      started = DateTime.add(w1, -1800)
      collector(started, community.id)
      key = make_ref()
      Process.put(key, {"pending", DateTime.add(w1, -100)})
      stub_report(started, key)
      refute Repo.exists?(from(s in DetectorState, where: s.community_id == ^community.id))
      refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))
      refute Repo.exists?(from(c in Call, where: c.community_id == ^community.id))
      call(community.id, DateTime.add(latest, -10), "success", nil)

      assert {:ok, _} =
               profile_job("initial_out_of_order_#{@delay}", fn ->
                 McpFindings.perform_at(DateTime.add(latest, 1))
               end)

      assert state(community.id).evaluation_status == "unavailable"
      refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))

      calls =
        for _ <- 1..6, do: call(community.id, DateTime.add(w1, -100), "rejected", "parameter")

      Process.put(key, {"healthy", nil})

      assert {:ok, _} =
               profile_job("confirmed_catchup_#{@delay}", fn ->
                 McpFindings.perform_at(DateTime.add(latest, 2))
               end)

      assert DateTime.diff(state(community.id).completed_until, w1) <= 2700
      assert {:ok, _} = McpFindings.perform_at(DateTime.add(latest, 3))
      refs = Enum.sort(Enum.map(calls, & &1.call_id))

      for scope <- [:global, {:community, community.id}] do
        scope_key = if scope == :global, do: "global", else: "community:#{community.id}"

        finding =
          Repo.get_by(Finding,
            environment: Window.environment(),
            scope_key: scope_key,
            detector: "mcp_parameter_error"
          )

        assert finding, "正常Cron追平后必须存在原W1 Finding"
        assert finding.active
        assert finding.window_from == DateTime.add(w1, -900)
        assert finding.window_until == w1
        assert finding.occurrences == 6
        assert Enum.sort(finding.evidence_refs) == refs

        assert {:ok, %{entries: entries}} =
                 Monitor.Findings.evidence(scope, finding.finding_id, %{})

        assert Enum.sort(Enum.map(entries, & &1.call_id)) == refs

        assert {:error, _} =
                 Monitor.Findings.evidence({:community, other.id}, finding.finding_id, %{})
      end

      assert state(community.id).scheduler_until == latest
      assert {:ok, _} = McpFindings.perform_at(DateTime.add(latest, 4))
      assert state(community.id).scheduler_until == latest

      assert Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error").occurrences ==
               6

      Process.delete(key)
    end
  end

  for fault <- ["timeout", "unverified", "collector"] do
    @fault fault
    @delay 3600
    test "P1-01 初次可见W2不能越过仍在途的W1，首次不可验证#{fault}恢复" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      {:ok, other} = mock_community(owner)
      latest = closed_now()
      w1 = DateTime.add(latest, -@delay)
      started = DateTime.add(w1, -1800)
      collector(started, community.id)
      key = make_ref()

      Process.put(
        key,
        {if(@fault == "collector", do: "pending", else: @fault), DateTime.add(w1, -100)}
      )

      nodes = Application.fetch_env(:groupher_server, :monitor_collection_expected_nodes)

      if @fault == "collector" do
        Application.put_env(:groupher_server, :monitor_collection_expected_nodes, [
          :missing@localhost
        ])

        on_exit(fn ->
          case nodes do
            {:ok, value} ->
              Application.put_env(:groupher_server, :monitor_collection_expected_nodes, value)

            :error ->
              Application.delete_env(:groupher_server, :monitor_collection_expected_nodes)
          end
        end)
      end

      stub_report(started, key)
      refute Repo.exists?(from(s in DetectorState, where: s.community_id == ^community.id))
      refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))
      refute Repo.exists?(from(c in Call, where: c.community_id == ^community.id))
      call(community.id, DateTime.add(latest, -10), "success", nil)

      assert {:ok, _} =
               profile_job("initial_out_of_order_#{@delay}", fn ->
                 McpFindings.perform_at(DateTime.add(latest, 1))
               end)

      unknown_states =
        Repo.all(from(s in DetectorState, where: s.environment == ^Window.environment()))

      case nodes do
        {:ok, value} ->
          Application.put_env(:groupher_server, :monitor_collection_expected_nodes, value)

        :error ->
          Application.delete_env(:groupher_server, :monitor_collection_expected_nodes)
      end

      refute Repo.exists?(from(f in Finding, where: f.community_id == ^community.id))

      calls =
        for _ <- 1..6, do: call(community.id, DateTime.add(w1, -100), "rejected", "parameter")

      Process.put(key, {"healthy", nil})

      assert {:ok, _} =
               profile_job("confirmed_catchup_#{@delay}", fn ->
                 McpFindings.perform_at(DateTime.add(latest, 2))
               end)

      assert DateTime.diff(state(community.id).completed_until, w1) <= 2700
      assert {:ok, _} = McpFindings.perform_at(DateTime.add(latest, 3))
      refs = Enum.sort(Enum.map(calls, & &1.call_id))

      for scope <- [:global, {:community, community.id}] do
        scope_key = if scope == :global, do: "global", else: "community:#{community.id}"

        finding =
          Repo.get_by(Finding,
            environment: Window.environment(),
            scope_key: scope_key,
            detector: "mcp_parameter_error"
          )

        assert finding, "正常Cron追平后必须存在原W1 Finding"
        assert finding.active
        assert finding.window_from == DateTime.add(w1, -900)
        assert finding.window_until == w1
        assert finding.occurrences == 6
        assert Enum.sort(finding.evidence_refs) == refs

        assert {:ok, %{entries: entries}} =
                 Monitor.Findings.evidence(scope, finding.finding_id, %{})

        assert Enum.sort(Enum.map(entries, & &1.call_id)) == refs

        assert {:error, _} =
                 Monitor.Findings.evidence({:community, other.id}, finding.finding_id, %{})
      end

      assert state(community.id).scheduler_until == latest
      assert {:ok, _} = McpFindings.perform_at(DateTime.add(latest, 4))
      assert state(community.id).scheduler_until == latest

      assert Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error").occurrences ==
               6

      assert unknown_states == []
      Process.delete(key)
    end
  end

  for status <- ["pending", "failed"], offset <- [-901, -1, 0, 4] do
    @status status
    @offset offset
    test "P1-02 #{@status}前沿距末端#{offset}秒，真实Job独立核验当前和基线窗" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      until = closed_now()
      started = DateTime.add(until, -3600)
      collector(started, community.id)
      key = make_ref()
      Process.put(key, {@status, DateTime.add(until, @offset)})
      stub_report(started, key)
      seed_windows(community.id, until)
      assert {:ok, _} = McpFindings.perform_at(DateTime.add(until, 5))

      findings =
        Repo.all(from(f in Finding, where: f.environment == ^Window.environment() and f.active))

      assert length(findings) == if(@offset >= 0, do: 4, else: 0)

      for scope <- [:global, {:community, community.id}] do
        assert {:ok, report} = Monitor.SourceHealth.read(:mcp, scope)
        assert report.producer.state == @status

        for delta <- [0, -900] do
          stop = DateTime.add(until, delta)

          {:ok, window} =
            Window.new(scope, %{
              from: DateTime.add(stop, -900),
              until: stop,
              ingested_before: DateTime.utc_now(:second)
            })

          assert {:ok, proof} = Monitor.Mcp.Health.coverage(report, window)
          assert proof.supported == @offset >= delta
        end
      end

      if @offset >= 0 do
        assert state(community.id).evaluation_status != "unavailable"
        assert state(community.id).scheduler_until == until
      else
        assert state(community.id).evaluation_status == "unavailable"
      end

      Process.delete(key)
    end
  end

  test "P1-02 连续三轮Cron均有当前新请求pending，完整旧窗仍推进且不恢复未知窗" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    latest = closed_now()
    first = DateTime.add(latest, -1800)
    started = DateTime.add(first, -3600)
    collector(started, community.id)
    key = make_ref()
    stub_report(started, key)
    seed_windows(community.id, first)

    for index <- 0..2 do
      until = DateTime.add(first, index * 900)

      if index > 0 do
        for _ <- 1..6, do: call(community.id, DateTime.add(until, -100), "rejected", "parameter")
      end

      Process.put(key, {"pending", DateTime.add(until, 4)})
      assert {:ok, _} = McpFindings.perform_at(DateTime.add(until, 5))
      assert state(community.id).scheduler_until == until
      assert state(community.id).evaluation_status != "unavailable"

      assert Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error").active
    end

    # 前沿仍在下一窗内部；即使Job看到了这个闭窗，也不能判为健康或恢复。
    assert {:ok, _} = McpFindings.perform_at(DateTime.add(latest, 905))
    assert state(community.id).evaluation_status == "unavailable"

    assert Repo.get_by!(Finding, community_id: community.id, detector: "mcp_parameter_error").active

    Process.delete(key)
  end

  test "完整旧窗可用时来源摘要仍真实显示当前pending，而非冒充healthy" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, facts} = GroupherServer.CMS.community_passport_scope(owner, community)
    until = closed_now()
    started = DateTime.add(until, -3600)
    collector(started, community.id)
    key = make_ref()
    Process.put(key, {"pending", DateTime.add(until, 4)})
    stub_report(started, key)
    call(community.id, DateTime.add(until, -100), "success", nil)

    assert {:ok, summary} =
             Monitor.Summary.read(
               {:community, community.id},
               "mcp",
               %GroupherServer.Auth.Actor{user: owner},
               facts,
               %{from: DateTime.add(until, -900), until: until}
             )

    assert summary.runtime.coverage.supported
    assert summary.runtime.success_ratio_ppm == 1_000_000
    assert summary.source_health.state == :unavailable
    assert summary.source_health.reason == :producer_delivery_pending
    Process.delete(key)
  end

  for fault <- [
        :baseline_failure,
        :current_failure,
        :attribution,
        :truncated,
        :topology,
        :producer_unverified
      ] do
    @fault fault
    test "可信前沿不能放宽#{fault}保护" do
      {:ok, owner} = db_insert(:user)
      {:ok, community} = mock_community(owner)
      until = closed_now()
      started = DateTime.add(until, -3600)
      collector(started, community.id)
      key = make_ref()

      Process.put(
        key,
        {if(@fault == :producer_unverified, do: "unverified", else: "pending"),
         DateTime.add(until, 4)}
      )

      stub_report(started, key)
      seed_windows(community.id, until)

      metadata = %{
        source: :mcp,
        result: :failure,
        reason: :mcp_write_failed,
        environment: Window.environment(),
        community_id: community.id
      }

      case @fault do
        :baseline_failure ->
          GenServer.cast(Monitor.Collection, {:event, metadata, DateTime.add(until, -1000)})

        :current_failure ->
          GenServer.cast(Monitor.Collection, {:event, metadata, DateTime.add(until, -100)})

        :attribution ->
          unknown =
            metadata |> Map.delete(:community_id) |> Map.put(:unattributed_target_failure, true)

          GenServer.cast(Monitor.Collection, {:event, unknown, DateTime.add(until, -100)})

        :truncated ->
          for n <- 1..300,
              do:
                GenServer.cast(
                  Monitor.Collection,
                  {:event, metadata, DateTime.add(until, -450 + n)}
                )

        :topology ->
          Application.put_env(:groupher_server, ProducerHealth, topology: :unverified)

        :producer_unverified ->
          :ok
      end

      assert {:ok, _} = McpFindings.perform_at(DateTime.add(until, 5))

      findings =
        Repo.all(from(f in Finding, where: f.environment == ^Window.environment() and f.active))

      assert length(findings) == if(@fault == :baseline_failure, do: 2, else: 0)
      assert Enum.all?(findings, &(&1.detector == "mcp_parameter_error"))
      Process.delete(key)
    end
  end

  defp closed_now do
    DateTime.from_unix!((div(DateTime.to_unix(DateTime.utc_now(:second)), 900) - 1) * 900)
  end

  defp collector(started, community) do
    :sys.replace_state(Monitor.Collection, &%{&1 | started_at: started})
    Monitor.Collection.event(:mcp, :success, %{community_id: community})
  end

  defp state(community) do
    Repo.get_by!(DetectorState, community_id: community, detector: "mcp_parameter_error")
  end

  defp seed_windows(community, until) do
    for _ <- 1..30, do: call(community, DateTime.add(until, -1000), "success", nil)
    for _ <- 1..20, do: call(community, DateTime.add(until, -100), "success", nil)
    for _ <- 1..10, do: call(community, DateTime.add(until, -100), "rejected", "authorization")
    for _ <- 1..6, do: call(community, DateTime.add(until, -100), "rejected", "parameter")
  end

  @frontier_fixtures "../../../../mcp/test/fixtures/producer-window-frontiers.json"
                     |> Path.expand(__DIR__)
                     |> File.read!()
                     |> Jason.decode!()

  for fixture <- @frontier_fixtures do
    @fixture fixture
    test "共享Worker报告原样保留字段 #{@fixture["state"]} #{@fixture["offset"]}" do
      original = @fixture["report"]
      {:ok, observed, _} = DateTime.from_iso8601(original["observed_at"])
      shift = DateTime.diff(DateTime.utc_now(:millisecond), observed, :millisecond)

      report =
        Enum.reduce(["started_at", "observed_at", "confirmed_until"], original, fn key, acc ->
          {:ok, at, _} = DateTime.from_iso8601(original[key])
          Map.put(acc, key, DateTime.to_iso8601(DateTime.add(at, shift, :millisecond)))
        end)

      assert Map.drop(report, ["started_at", "observed_at", "confirmed_until"]) ==
               Map.drop(original, ["started_at", "observed_at", "confirmed_until"])

      {:ok, stop, _} = DateTime.from_iso8601(@fixture["until"])
      stop = DateTime.add(stop, shift, :millisecond)
      :sys.replace_state(Monitor.Collection, &%{&1 | started_at: DateTime.add(stop, -7200)})
      Monitor.Collection.event(:mcp, :success, %{})
      Req.Test.stub(__MODULE__, &Req.Test.json(&1, report))
      assert {:ok, signals} = Monitor.SourceHealth.read(:mcp, :global)
      assert signals.producer.verified

      {:ok, window} =
        Window.new(:global, %{
          from: DateTime.add(stop, -900),
          until: stop,
          ingested_before: DateTime.utc_now(:second)
        })

      assert {:ok, proof} = Monitor.Mcp.Health.coverage(signals, window)
      assert proof.supported == @fixture["offset"] >= 0
    end
  end

  # 自由构造额外状态变化；上方共享合同测试逐份保留Worker报告原字段。
  defp stub_report(started, key) do
    Req.Test.stub(__MODULE__, fn conn ->
      {status, frontier} = Process.get(key)
      observed = DateTime.utc_now()
      pending = if status == "pending", do: 6, else: 0
      failed = if status == "failed", do: 6, else: 0

      if status == "timeout" do
        Req.Test.transport_error(conn, :timeout)
      else
        Req.Test.json(
          conn,
          %{
            "protocol_version" => 1,
            "producer_id" => "a4b9a873-83e0-4f5c-a730-f794df90cd29",
            "state" => status,
            "started_at" => DateTime.to_iso8601(started),
            "observed_at" => DateTime.to_iso8601(observed),
            "confirmed_until" => DateTime.to_iso8601(frontier || observed),
            "pending_count" => pending,
            "failed_count" => failed,
            "started_count" => 7,
            "acknowledged_count" => 7 - pending - failed
          }
        )
      end
    end)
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
        "R4_MCP_JOB_SQL " <>
          Jason.encode!(%{
            scenario: label,
            job_total_us: elapsed,
            sql_count: length(samples),
            sql_query_us: Enum.sum(Enum.map(samples, & &1.query_us)),
            sql_total_us: Enum.sum(Enum.map(samples, & &1.total_us)),
            sql_queue_us: Enum.sum(Enum.map(samples, & &1.queue_us)),
            operations: Enum.frequencies_by(samples, & &1.operation),
            sources: Enum.frequencies_by(samples, & &1.source),
            statements: Enum.frequencies_by(samples, & &1.statement)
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
         source: metadata[:source] || "transaction",
         statement: query,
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
