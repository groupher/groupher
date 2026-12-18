defmodule GroupherServer.Monitor.Collection do
  @moduledoc """
  独立于监控数据库保存本节点的采集信号，并向 Telemetry 发出有界的脱敏事实。

      写入结果 -> Telemetry / 内存信号 -> 按实际社区隔离的采集健康

  重启后覆盖起点重置；没有入口活动不能推断采集失败。此处不保存凭据或请求内容。
  """
  use GenServer

  @table __MODULE__

  @doc "启动本节点采集信号表。"
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :protected, read_concurrency: true])
    {:ok, %{started_at: DateTime.utc_now(:second)}}
  end

  @doc "报告一次服务端已确定的采集结果，不依赖 Repo。"
  def event(source, result, attrs \\ %{}) when source in [:api, :access, :logs, :mcp] do
    metadata =
      Map.take(attrs, [:community_id, :reason, :mode])
      |> Map.merge(%{
        source: source,
        result: result,
        environment: GroupherServer.Monitor.Findings.Window.environment()
      })

    :telemetry.execute([:groupher, :monitor, :collection], %{count: 1}, metadata)
    GenServer.cast(__MODULE__, {:event, metadata, DateTime.utc_now(:second)})
    {:ok, :reported}
  end

  @doc "读取当前节点的真实范围信号；不把平台未知归属或失败数分配给社区。"
  def snapshot(source, scope, mode \\ nil) do
    case :ets.lookup(
           @table,
           {GroupherServer.Monitor.Findings.Window.environment(), source, mode, scope}
         ) do
      [{_, value}] -> {:ok, value}
      [] -> {:ok, %{state: :not_observed}}
    end
  rescue
    ArgumentError -> {:ok, %{state: :unavailable}}
  end

  @impl true
  def handle_cast({:event, metadata, at}, state) do
    scopes =
      case metadata[:community_id] do
        id when is_integer(id) and id > 0 -> [:global, {:community, id}]
        _ -> [:global]
      end

    for scope <- scopes do
      key = {metadata.environment, metadata.source, metadata[:mode], scope}

      previous =
        case :ets.lookup(@table, key) do
          [{_, value}] ->
            value

          [] ->
            initial = %{
              observed_since: state.started_at,
              succeeded: 0,
              failed: 0,
              activity: 0,
              failures: %{}
            }

            if scope == :global, do: Map.put(initial, :unattributed, 0), else: initial
        end

      counter =
        case metadata.result do
          :success -> :succeeded
          :failure -> :failed
          :activity -> :activity
        end

      updated = previous |> Map.update!(counter, &(&1 + 1)) |> Map.put(:state, :observed)

      time_key =
        case metadata.result do
          :success -> :last_success_at
          :failure -> :last_failure_at
          :activity -> :last_activity_at
        end

      updated = Map.put(updated, time_key, latest(previous[time_key], at))
      updated = Map.put(updated, :last_activity_at, latest(previous[:last_activity_at], at))

      updated =
        if scope == :global and metadata.source == :api and metadata.result == :success and
             is_nil(metadata[:community_id]) do
          Map.update!(updated, :unattributed, &(&1 + 1))
        else
          updated
        end

      updated =
        if metadata.result == :failure do
          Map.update!(
            updated,
            :failures,
            &Map.update(&1, metadata[:reason] || :unknown, 1, fn count -> count + 1 end)
          )
        else
          updated
        end

      :ets.insert(@table, {key, updated})
    end

    {:noreply, state}
  end

  defp latest(nil, at), do: at
  defp latest(previous, at), do: if(DateTime.after?(at, previous), do: at, else: previous)
end
