defmodule GroupherServer.Observer.Findings.McpParameterError do
  @moduledoc """
  按工具、失败字段和错误码检测托管 MCP 参数错误集中。

      调用窗口 -> McpQuery -> 参数错误分组 -> Finding 候选项
  """
  @behaviour GroupherServer.Observer.Findings.Detector

  alias GroupherServer.Observer
  alias Observer.Findings.{McpQuery, Window}

  @min_count 5
  @min_ratio 100_000

  @impl true
  def key, do: "mcp_parameter_error"

  @impl true
  def version, do: 1

  @impl true
  def detect(%Window{scope: :global} = window, _) do
    findings =
      window
      |> McpQuery.parameter_groups()
      |> Enum.filter(&threshold_met?(&1.occurrences, &1.total))
      |> Enum.map(fn group ->
        field = group.field || "arguments"
        reason = field <> ":" <> group.code
        title = group.tool <> " 参数错误集中"

        McpQuery.candidate(group, reason, title, %{
          "failure_stage" => "parameter",
          "failure_field" => group.field,
          "error_code" => group.code,
          "minimum_calls" => @min_count,
          "minimum_ratio_ppm" => @min_ratio
        })
      end)

    {:ok, findings}
  end

  def detect(_, _), do: {:error, :invalid_finding_scope}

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
