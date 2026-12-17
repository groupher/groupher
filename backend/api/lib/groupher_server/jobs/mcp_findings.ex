defmodule GroupherServer.Jobs.McpFindings do
  @moduledoc """
  周期计算托管 MCP 工具全局发现。

      Oban Cron -> McpFindings -> 两个 MCP Detector -> Findings Store
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  alias GroupherServer.Observer

  @doc """
  使用同一日窗分别发布两个全局 Detector 的结果。

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    until = DateTime.utc_now(:second)
    filters = %{until: until, from: DateTime.add(until, -1, :day), ingested_before: until}

    results =
      Enum.map([:mcp_parameter_error, :mcp_authorization_rate], fn detector ->
        Observer.finding_scan(:global, detector, filters)
      end)

    case Enum.find(results, &match?({:error, _}, &1)) do
      nil -> {:ok, :pass}
      error -> error
    end
  end
end
