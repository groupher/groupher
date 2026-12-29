defmodule GroupherServer.Monitor.API.Coverage do
  @moduledoc """
  将独立采集信号用于指标资格，不把未知当 0，也不向社区返回平台故障数量。

      授权后的统计窗口 -> 本节点覆盖与故障 -> 指标可用性

  生产环境必须核验已声明的 Collector 拓扑；未声明或缺失节点时指标不可用。
  """
  alias GroupherServer.Monitor

  @doc "一次读取已授权范围信号；社区不携带平台计数。"
  def read(source, range, mode \\ nil) do
    Monitor.SourceHealth.read(source, range, mode)
  end

  @doc "重复使用同一信号判断各桶，不重复加载，也不把未知补为零。"
  def assess(%{local: local, attribution_failure_at: unknown_at} = signals, from, until, snapshot) do
    reasons =
      []
      |> reason(local.state != :observed, :not_observed)
      |> reason(not DateTime.before?(from, snapshot.visible_until), :window_not_observed)
      |> reason(DateTime.before?(from, snapshot.retained_after), :retention_truncated)
      |> reason(
        is_nil(local[:observed_since]) or DateTime.before?(from, local[:observed_since]),
        :coverage_started_late
      )
      |> reason(
        failure_in?(local[:failure_times], local[:last_failure_at], from, until),
        :collection_failed
      )
      |> reason(at_or_after?(local[:failure_history_after], from), :health_history_truncated)
      |> reason(
        failure_in?(signals[:attribution_failure_times], unknown_at, from, until),
        :attribution_unavailable
      )
      |> reason(
        at_or_after?(signals[:attribution_history_after], from),
        :health_history_truncated
      )
      |> reason(not signals.verified, signals.topology_reason || :collector_topology_unverified)

    {:ok,
     %{
       supported: reasons == [],
       report_scope: signals.report_scope,
       coverage_from: local[:observed_since],
       reasons: reasons,
       covered_from:
         Enum.max([from, snapshot.retained_after, local[:observed_since] || from], DateTime),
       covered_until: Enum.min([until, snapshot.visible_until], DateTime),
       state:
         cond do
           reasons != [] -> :unavailable
           DateTime.after?(until, snapshot.visible_until) -> :partial
           true -> :complete
         end
     }}
  end

  defp failure_in?(nil, last, from, until), do: failure_in?([last], nil, from, until)

  defp failure_in?(times, _, from, until) do
    Enum.any?(times, fn at ->
      not is_nil(at) and at_or_after?(at, from) and DateTime.before?(at, until)
    end)
  end

  defp reason(reasons, true, reason), do: reasons ++ [reason]
  defp reason(reasons, false, _), do: reasons
  defp at_or_after?(nil, _), do: false
  defp at_or_after?(at, from), do: not DateTime.before?(at, from)
end
