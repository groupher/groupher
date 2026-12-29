defmodule GroupherServer.Monitor.Findings.ApiExecutionFailureRate do
  @moduledoc """
  API execution 规则；共享资格、生命周期策略和稳定证据。

      API 执行事实 -> ApiQuery 执行样本 -> 失败组判断 -> Lifecycle
  """
  @behaviour GroupherServer.Monitor.Findings.Detector
  alias GroupherServer.Monitor
  alias Monitor.Findings.ApiQuery
  @impl true
  def key, do: "api_execution_failure_rate"
  @impl true
  def version, do: 1
  @impl true
  def detect(window, opts), do: ApiQuery.detect(window, :execution, opts)
  @impl true
  def evidence(scope, finding, opts), do: ApiQuery.evidence(scope, finding, opts)
end
