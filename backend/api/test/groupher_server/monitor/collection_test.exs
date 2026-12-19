defmodule GroupherServer.Test.Monitor.CollectionTest do
  use ExUnit.Case, async: false
  alias GroupherServer.Monitor
  alias Monitor.Collection

  test "节点信号按实际社区隔离，未知归属只计入平台，元数据不含凭据" do
    community = System.unique_integer([:positive]) + 900_000_000
    other = community + 1
    owner = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:groupher, :monitor, :collection],
      fn _, measurements, metadata, _ ->
        send(owner, {:signal, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    Collection.event(:api, :failure, %{
      community_id: community,
      reason: :api_request_not_recorded,
      credential_id: 123,
      variables: %{secret: "private-marker"}
    })

    Collection.event(:api, :failure, %{community_id: other, reason: :api_usage_not_recorded})
    Collection.event(:api, :success, %{})
    :sys.get_state(Collection)
    assert {:ok, a} = Collection.snapshot(:api, {:community, community})
    assert a.failed == 1
    assert a.succeeded == 0
    assert a.failures == %{api_request_not_recorded: 1}
    refute Map.has_key?(a, :unattributed)

    assert {:ok, %{failed: 1, failures: %{api_usage_not_recorded: 1}}} =
             Collection.snapshot(:api, {:community, other})

    assert_receive {:signal, %{count: 1},
                    %{source: :api, result: :failure, community_id: ^community} = metadata}

    refute Map.has_key?(metadata, :credential_id)
    refute Map.has_key?(metadata, :variables)
    assert {:ok, %{unattributed: unknown}} = Collection.snapshot(:api, :global)
    assert unknown >= 1
  end

  test "故障时间保留有界历史且截断窗口不能宣称健康" do
    community = System.unique_integer([:positive]) + 700_000_000
    at = DateTime.utc_now(:second)

    keys = [
      {Monitor.Findings.Window.environment(), :api, nil, :global},
      {Monitor.Findings.Window.environment(), :api, nil, {:community, community}}
    ]

    previous = Enum.map(keys, &{&1, :ets.lookup(Collection, &1)})

    on_exit(fn ->
      :sys.replace_state(Collection, fn state ->
        Enum.each(previous, fn {key, rows} ->
          :ets.delete(Collection, key)
          Enum.each(rows, &:ets.insert(Collection, &1))
        end)

        state
      end)
    end)

    metadata = %{
      environment: Monitor.Findings.Window.environment(),
      source: :api,
      result: :failure,
      community_id: community,
      reason: :write_failed
    }

    for second <- 1..300 do
      GenServer.cast(Collection, {:event, metadata, DateTime.add(at, second)})
    end

    assert {:ok, snapshot} = Collection.snapshot(:api, {:community, community})
    assert length(snapshot.failure_times) == 256
    assert snapshot.failure_history_after == DateTime.add(at, 44)
    assert DateTime.add(at, 300) in snapshot.failure_times
  end

  test "API 与 MCP 的准入故障信号独立" do
    community = System.unique_integer([:positive]) + 800_000_000

    Collection.event(:access, :failure, %{
      community_id: community,
      mode: :mcp,
      reason: :access_write_failed
    })

    :sys.get_state(Collection)

    assert {:ok, %{state: :not_observed}} =
             Collection.snapshot(:access, {:community, community}, :api)

    assert {:ok, %{failed: 1}} = Collection.snapshot(:access, {:community, community}, :mcp)
  end
end
