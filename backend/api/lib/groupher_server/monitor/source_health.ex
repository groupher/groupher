defmodule GroupherServer.Monitor.SourceHealth do
  @moduledoc """
  验证已声明的 Collector 拓扑，聚合独立于监控数据库的采集信号。

      声明节点 -> RPC 身份 / 环境核验 -> 当前范围信号 -> 覆盖资格

  未声明的生产拓扑不被当作单节点环境。节点重启的最新覆盖起点由指标窗口再次核验。
  """
  alias GroupherServer.Monitor
  alias Monitor.Findings.Window
  @timeout 1000
  @sources [:api, :access, :logs, :mcp]

  @doc "只聚合调用方已授权范围，社区只得到该范围的计数及未知归属资格时间。"
  def read(source, range, mode \\ nil) when source in @sources do
    environment = Window.environment()

    result =
      case topology() do
        {:ok, nodes, report_scope} ->
          collect(nodes, report_scope, source, range, mode, environment)

        {:error, reason} ->
          {:ok, report} = collect([node()], :node, source, range, mode, environment)

          {:ok,
           %{
             report
             | verified: false,
               topology_reason: reason,
               local: Map.put(report.local, :state, :unavailable)
           }}
      end

    qualify_producer(result, source)
  end

  defp qualify_producer({:ok, report}, :mcp) do
    {:ok, producer} = Monitor.Mcp.ProducerHealth.read()

    local =
      if producer.state == "healthy" do
        report.local
      else
        Map.put(report.local, :state, :unavailable)
      end

    {:ok,
     Map.merge(report, %{
       producer: producer,
       local: local,
       verified: report.verified and producer.verified,
       topology_reason: report.topology_reason || producer.reason
     })}
  end

  defp qualify_producer(result, _), do: result

  @doc "声明为唯一真相；数量模式不将已经丢失的节点静默排除。"
  def topology do
    nodes = Application.get_env(:groupher_server, :monitor_collection_expected_nodes)
    count = Application.get_env(:groupher_server, :monitor_collection_expected_count)
    connected = Enum.uniq([node() | Node.list()])

    cond do
      is_list(nodes) and length(nodes) in 1..64 and Enum.all?(nodes, &is_atom/1) and
          length(Enum.uniq(nodes)) == length(nodes) ->
        {:ok, nodes, :cluster}

      not is_nil(nodes) ->
        {:error, :invalid_collector_topology}

      is_integer(count) and count in 1..64 and length(connected) == count ->
        {:ok, connected, :cluster}

      is_integer(count) and count in 1..64 ->
        {:error, :collector_nodes_missing}

      not is_nil(count) ->
        {:error, :invalid_collector_topology}

      Application.fetch_env!(:groupher_server, :env) in [:prod, "prod", "production"] ->
        {:error, :collector_topology_unverified}

      true ->
        {:ok, [node()], :node}
    end
  end

  defp collect(nodes, report_scope, source, range, mode, environment) do
    results =
      nodes
      |> Task.async_stream(fn target -> node_report(target, source, range, mode, environment) end,
        max_concurrency: 64,
        ordered: true,
        timeout: 1500,
        on_timeout: :kill_task
      )
      |> Enum.map(fn
        {:ok, {:ok, report}} -> {:ok, report}
        {:ok, {:error, reason}} -> {:error, reason}
        {:exit, _} -> {:error, :collector_unreachable}
      end)

    reports = for {:ok, report} <- results, do: report
    errors = for {:error, reason} <- results, do: reason
    aggregate = aggregate(reports, range)
    aggregate = if errors == [], do: aggregate, else: Map.put(aggregate, :state, :unavailable)

    {:ok,
     %{
       local: aggregate,
       attribution_failure_at: latest(Enum.map(reports, & &1.attribution_failure_at)),
       attribution_failure_times: Enum.flat_map(reports, & &1.attribution_failure_times),
       attribution_history_after: latest(Enum.map(reports, & &1.attribution_history_after)),
       report_scope: report_scope,
       verified: errors == [] and length(reports) == length(nodes),
       topology_reason: List.first(errors)
     }}
  end

  defp node_report(target, source, range, mode, environment) do
    with true <- target in [node() | Node.list()],
         {:ok,
          %{environment: ^environment, protocol_version: 1, observed_since: %DateTime{} = started}} <-
           rpc(target, :describe),
         {:ok, scoped} <- rpc(target, {:snapshot, {environment, source, mode, range}}),
         {:ok, global} <- attribution_report(target, source, range, mode, environment, scoped) do
      {:ok,
       %{
         scoped: Map.put(scoped, :observed_since, started),
         attribution_failure_at: global[:last_unattributed_failure_at],
         attribution_failure_times: global[:attribution_failure_times] || [],
         attribution_history_after: global[:attribution_history_after]
       }}
    else
      false -> {:error, :collector_unreachable}
      {:ok, %{environment: ^environment}} -> {:error, :collector_protocol_invalid}
      {:ok, %{environment: _}} -> {:error, :collector_environment_mismatch}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :collector_protocol_invalid}
    end
  end

  defp attribution_report(target, source, range, mode, environment, _scoped)
       when source in [:logs, :mcp] and range != :global do
    rpc(target, {:snapshot, {environment, source, mode, :global}})
  end

  defp attribution_report(_, :api, :global, _, _, scoped), do: {:ok, scoped}

  defp attribution_report(target, :api, _, _, environment, _) do
    rpc(target, {:snapshot, {environment, :api, nil, :global}})
  end

  defp attribution_report(target, :access, _, :api, environment, _) do
    rpc(target, {:snapshot, {environment, :api, nil, :global}})
  end

  defp attribution_report(_, _, _, _, _, _), do: {:ok, %{}}

  defp rpc(target, message) do
    GenServer.call({Monitor.Collection, target}, message, @timeout)
  catch
    :exit, _ -> {:error, :collector_unreachable}
  end

  defp aggregate([], _), do: %{state: :unavailable}

  defp aggregate(reports, range) do
    values = Enum.map(reports, & &1.scoped)
    initial = %{succeeded: 0, failed: 0, activity: 0, failures: %{}}

    totals =
      Enum.reduce(values, initial, fn value, acc ->
        %{
          succeeded: acc.succeeded + (value[:succeeded] || 0),
          failed: acc.failed + (value[:failed] || 0),
          activity: acc.activity + (value[:activity] || 0),
          failures: Map.merge(acc.failures, value[:failures] || %{}, fn _, a, b -> a + b end)
        }
      end)

    totals =
      Map.merge(totals, %{
        state:
          if(Enum.any?(values, &(&1.state == :observed)), do: :observed, else: :not_observed),
        observed_since: latest(Enum.map(values, & &1.observed_since)),
        last_success_at: latest(Enum.map(values, & &1[:last_success_at])),
        last_failure_at: latest(Enum.map(values, & &1[:last_failure_at])),
        failure_times: Enum.flat_map(values, &(&1[:failure_times] || [])),
        failure_history_after: latest(Enum.map(values, & &1[:failure_history_after])),
        last_activity_at: latest(Enum.map(values, & &1[:last_activity_at]))
      })

    if range == :global do
      Map.put(totals, :unattributed, Enum.sum(Enum.map(values, &(&1[:unattributed] || 0))))
    else
      totals
    end
  end

  defp latest(values) do
    case Enum.reject(values, &is_nil/1) do
      [] -> nil
      times -> Enum.max(times, DateTime)
    end
  end
end
