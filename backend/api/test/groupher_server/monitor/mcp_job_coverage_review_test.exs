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
