defmodule GroupherServer.Monitor.Findings.ApiServerErrorRate do
  @moduledoc """
  API server 规则；共享资格、生命周期策略和稳定证据。

      API 完成请求 -> ApiQuery HTTP 样本 -> 服务错误组判断 -> Lifecycle
  """
  @behaviour GroupherServer.Monitor.Findings.Detector
  alias GroupherServer.Monitor
  alias Monitor.Findings.ApiQuery
  @impl true
  def key, do: "api_server_error_rate"
  @impl true
  def version, do: 1
  @impl true
  def detect(window, opts), do: ApiQuery.detect(window, :server, opts)
  @impl true
  def evidence(scope, finding, opts), do: ApiQuery.evidence(scope, finding, opts)
end
