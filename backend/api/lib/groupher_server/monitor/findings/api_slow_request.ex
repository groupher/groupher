defmodule GroupherServer.Monitor.Findings.ApiSlowRequest do
  @moduledoc """
  API slow 规则；共享资格、生命周期策略和稳定证据。

      API 耗时样本 -> ApiQuery 阈值聚合 -> 慢请求组判断 -> Lifecycle
  """
  @behaviour GroupherServer.Monitor.Findings.Detector
  alias GroupherServer.Monitor
  alias Monitor.Findings.ApiQuery
  @impl true
  def key, do: "api_slow_request"
  @impl true
  def version, do: 1
  @impl true
  def detect(window, opts), do: ApiQuery.detect(window, :slow, opts)
  @impl true
  def evidence(scope, finding, opts), do: ApiQuery.evidence(scope, finding, opts)
end
