defmodule GroupherServer.Monitor.Findings.McpParameterError do
  @moduledoc """
  按工具、失败字段和错误码检测托管 MCP 参数错误集中。

      调用窗口 -> McpQuery -> 参数错误分组 -> Finding 候选项
  """
  @behaviour GroupherServer.Monitor.Findings.Detector

  alias GroupherServer.Monitor
  alias Monitor.Findings.{McpQuery, Window}

  @min_count 5
  @min_ratio 100_000

  @impl true
  def key, do: "mcp_parameter_error"

  @impl true
  def version, do: 2

  @impl true
  def detect(%Window{} = window, options) do
    sample = McpQuery.parameter_groups(window)

    groups =
      sample.groups
      |> Enum.map(fn group ->
        field = group.field || "arguments"
        reason = field <> ":" <> group.code

        outcome =
          cond do
            group.total < @min_count -> :insufficient
            threshold_met?(group.occurrences, group.total) -> :hit
            McpQuery.ratio(group.occurrences, group.total) <= div(@min_ratio, 2) -> :recovered
            true -> :hold
          end

        judgement = %{
          source: "mcp",
          component: group.tool,
          reason: reason,
          outcome: outcome,
          sample_count: group.total
        }

        if outcome == :hit do
          candidate =
            McpQuery.candidate(group, reason, group.tool <> " 参数错误集中", %{
              "failure_stage" => "parameter",
              "failure_field" => group.field,
              "error_code" => group.code,
              "minimum_calls" => @min_count,
              "minimum_ratio_ppm" => @min_ratio
            })

          Map.put(judgement, :candidate, candidate)
        else
          judgement
        end
      end)

    validity =
      if Enum.any?(sample.tool_totals, fn {_, total} -> total >= @min_count end) do
        :valid
      else
        :insufficient
      end

    result =
      %{
        groups: groups,
        validity: validity,
        sample_count: sample.sample_count,
        policy: %{step_seconds: 900, trigger_windows: 1, recovery_windows: 1, cooldown_seconds: 0}
      }

    {:ok, McpQuery.qualify(result, window, options)}
  end

  @doc "返回足以评估参数错误阈值的最小样本数。"
  def minimum_sample, do: @min_count

  @doc "按检测入口的次数和占比口径判断同一分组。"
  def threshold_met?(count, total) do
    count >= @min_count and McpQuery.ratio(count, total) >= @min_ratio
  end

  @impl true
  def evidence(scope, finding, options) do
    field = finding.metrics["failure_field"]

    McpQuery.evidence(scope, finding, options, %{
      failure_stage: "parameter",
      failure_field: field,
      missing_failure_field: is_nil(field),
      error_code: finding.metrics["error_code"]
    })
  end
end
