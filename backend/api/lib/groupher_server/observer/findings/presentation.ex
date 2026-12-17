defmodule GroupherServer.Observer.Findings.Presentation do
  @moduledoc """
  从检测结果投影分类、严重程度和带单位的影响，用于统一的发现字段。

      发现指标 -> 分类和严重程度 -> 带单位的影响
  """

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

  defp description(finding) do
    {:other, impact(finding.occurrences, :occurrences), false}
  end

  defp impact(count, unit, unknown? \\ false) do
    %{count: if(count == 0 and unknown?, do: nil, else: count), unit: unit, unknown: unknown?}
  end
end
