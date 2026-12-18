defmodule GroupherServer.Monitor.Findings.Presentation do
  @moduledoc """
  从检测结果投影分类、严重程度和带单位的影响，用于统一的发现字段。

      发现指标 -> 分类和严重程度 -> 带单位的影响
  """

  alias GroupherServer.Monitor
  alias Monitor.Findings.ApiRules

  @doc "保留技术原因，按检测规则附上独立的产品分类和影响。"
  def describe(finding) do
    {category, impact, high?} = description(finding)

    finding
    |> Map.put(:category, category)
    |> Map.put(:impact, impact)
    |> Map.put(:severity, if(high?, do: :high, else: :warning))
  end

  defp description(%{detector: "ticket_projection_failure", metrics: metrics}) do
    unknown = (metrics["unknown_impact_attempts"] || 0) > 0

    {:ticket_sync, impact(metrics["tickets"], :tickets, unknown),
     (metrics["pending_changes"] || 0) >= 10}
  end

  defp description(%{detector: "command_pending", metrics: metrics}) do
    {:command_confirmation, impact(metrics["commands"], :commands),
     (metrics["commands"] || 0) >= 10}
  end

  defp description(%{detector: "mcp_parameter_error"} = finding) do
    {:mcp_input, impact(finding.occurrences, :calls), finding.ratio_ppm >= 300_000}
  end

  defp description(%{detector: "mcp_authorization_rate"} = finding) do
    {:mcp_authorization, impact(finding.occurrences, :calls), finding.ratio_ppm >= 250_000}
  end

  defp description(%{detector: "api_server_error_rate"} = finding) do
    api_description(finding, :server, :api_server, :requests)
  end

  defp description(%{detector: "api_execution_failure_rate"} = finding) do
    api_description(finding, :execution, :api_execution, :requests)
  end

  defp description(%{detector: "api_authorization_rate"} = finding) do
    api_description(finding, :authorization, :api_authorization, :decisions)
  end

  defp description(%{detector: "api_slow_request"} = finding) do
    api_description(finding, :slow, :api_performance, :requests)
  end

  defp description(finding) do
    {:other, impact(finding.occurrences, :occurrences), false}
  end

  defp api_description(finding, type, category, unit) do
    {trigger, _} = ApiRules.thresholds(type)
    {category, impact(finding.occurrences, unit), finding.ratio_ppm >= trigger * 2}
  end

  defp impact(count, unit, unknown? \\ false) do
    %{count: if(count == 0 and unknown?, do: nil, else: count), unit: unit, unknown: unknown?}
  end
end
