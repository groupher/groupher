defmodule GroupherServer.Monitor.Findings.ApiAuthorizationRate do
  @moduledoc """
  API authorization 规则；共享资格、生命周期策略和稳定证据。

      API 根字段决定 -> ApiQuery 资格聚合 -> 授权拒绝组判断 -> Lifecycle
  """
  @behaviour GroupherServer.Monitor.Findings.Detector
  alias GroupherServer.Monitor
  alias Monitor.Findings.ApiQuery
  @impl true
  def key, do: "api_authorization_rate"
  @impl true
  def version, do: 1
  @impl true
  def detect(window, opts), do: ApiQuery.detect(window, :authorization, opts)
  @impl true
  def evidence(scope, finding, opts), do: ApiQuery.evidence(scope, finding, opts)
end
