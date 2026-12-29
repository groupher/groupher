defmodule GroupherServer.Test.Monitor.SourceHealthTest do
  use ExUnit.Case, async: false
  alias GroupherServer.Monitor
  alias Monitor.{Collection, SourceHealth}

  setup do
    keys = [
      :monitor_environment,
      :env,
      :monitor_collection_expected_nodes,
      :monitor_collection_expected_count
    ]

    saved = Map.new(keys, &{&1, Application.fetch_env(:groupher_server, &1)})

    Application.put_env(
      :groupher_server,
      :monitor_environment,
      "source-health-" <> Ecto.UUID.generate()
    )

    Application.delete_env(:groupher_server, :monitor_collection_expected_nodes)
    Application.delete_env(:groupher_server, :monitor_collection_expected_count)

    on_exit(fn ->
      Enum.each(saved, fn {key, value} ->
        case value do
          {:ok, original} -> Application.put_env(:groupher_server, key, original)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end)

    :ok
  end

  test "未声明生产拓扑不能把本节点当环境全覆盖" do
    Application.put_env(:groupher_server, :env, :prod)

    assert {:ok,
            %{
              verified: false,
              report_scope: :node,
              topology_reason: :collector_topology_unverified
            }} = SourceHealth.read(:api, :global)
  end

  test "显式本节点拓扑可核验，社区不得得到平台及其他社区数量" do
    Application.put_env(:groupher_server, :monitor_collection_expected_nodes, [node()])
    a = System.unique_integer([:positive]) + 900_000_000
    b = a + 1
    Collection.event(:api, :success, %{community_id: a})
    Collection.event(:api, :failure, %{community_id: b, reason: :api_request_not_recorded})
    Collection.event(:api, :success, %{})

    assert {:ok, %{verified: true, report_scope: :cluster, local: local}} =
             SourceHealth.read(:api, {:community, a})

    assert local.succeeded == 1
    assert local.failed == 0
    refute Map.has_key?(local, :unattributed)
    assert %DateTime{} = local.observed_since
  end

  test "缺失节点和配置数量不符均不返回正常" do
    Application.put_env(:groupher_server, :monitor_collection_expected_count, 64)

    assert {:ok, %{verified: false, topology_reason: :collector_nodes_missing}} =
             SourceHealth.read(:api, :global)

    Application.delete_env(:groupher_server, :monitor_collection_expected_count)

    Application.put_env(:groupher_server, :monitor_collection_expected_nodes, [
      :missing_collector@localhost
    ])

    assert {:ok, %{verified: false, topology_reason: :collector_unreachable}} =
             SourceHealth.read(:api, :global)
  end

  test "API未知目标故障不能污染MCP或Logs来源资格" do
    id = System.unique_integer([:positive]) + 900_000_000
    Collection.event(:api, :failure, %{credential_id: 9001, reason: :api_usage_not_recorded})
    Collection.event(:mcp, :success, %{community_id: id})
    assert {:ok, %{attribution_failure_at: nil}} = SourceHealth.read(:mcp, {:community, id})

    assert {:ok, %{attribution_failure_at: %DateTime{}}} =
             SourceHealth.read(:api, {:community, id})
  end
end
