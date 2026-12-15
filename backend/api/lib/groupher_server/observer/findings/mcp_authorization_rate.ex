defmodule GroupherServer.Observer.Findings.McpAuthorizationRate do
  @moduledoc """
  比较同一工具的可比窗口，检测托管 MCP 授权拒绝率上升。

      可比窗口 -> McpQuery -> 授权拒绝率 -> Finding 候选项
  """
  @behaviour GroupherServer.Observer.Findings.Detector

  alias GroupherServer.Observer
  alias Observer.Findings.{McpQuery, Window}

  @min_sample 30
  @min_rejected 5
  @min_increase_ppm 100_000

  @impl true
  def key, do: "mcp_authorization_rate"

  @impl true
  def version, do: 1

  @impl true
  def detect(%Window{scope: :global} = window, _) do
    duration = DateTime.diff(window.until, window.from, :second)
    previous = %{window | from: DateTime.add(window.from, -duration, :second), until: window.from}
    baselines = McpQuery.authorization_groups(previous)

    candidates =
      window
      |> McpQuery.authorization_groups()
      |> Enum.flat_map(fn {tool, current} -> finding(current, Map.get(baselines, tool)) end)

    {:ok, candidates}
  end

  def detect(_, _), do: {:error, :invalid_finding_scope}

  defp finding(%{total: total, occurrences: rejected} = current, %{
         total: historical_total,
         occurrences: historical_rejected
       }) do
    if threshold_met?(rejected, total, historical_rejected, historical_total) do
      [
        McpQuery.candidate(current, "authorization_rate_increase", current.tool <> " 授权拒绝率上升", %{
          "failure_stage" => "authorization",
          "baseline_calls" => historical_total,
          "baseline_rejections" => historical_rejected,
          "baseline_ratio_ppm" => McpQuery.ratio(historical_rejected, historical_total),
          "minimum_sample" => @min_sample,
          "minimum_increase_ppm" => @min_increase_ppm
        })
      ]
    else
      []
    end
  end

  defp finding(_, _), do: []

  @doc "返回授权异常检测所需的当前或基线最小样本数。"
  def minimum_sample, do: @min_sample

  @doc "按检测入口的最小样本和增幅口径判断授权异常。"
  def threshold_met?(count, total, historical_count, historical_total)
      when total >= @min_sample and historical_total >= @min_sample and count >= @min_rejected do
    current = McpQuery.ratio(count, total)
    historical = McpQuery.ratio(historical_count, historical_total)

    current - historical >= @min_increase_ppm and current >= historical * 2
  end

  def threshold_met?(_, _, _, _), do: false

  @impl true
  def evidence(scope, finding, options) do
    McpQuery.evidence(scope, finding, options, %{failure_stage: "authorization"})
  end
end
