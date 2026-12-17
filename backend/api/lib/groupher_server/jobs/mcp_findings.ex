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

    scan_communities(0, filters, scan(:global, filters))
  end

  defp scan_communities(after_id, filters, outcome) do
    with {:ok, ids} <- Observer.mcp_finding_communities(after_id, 50, filters.until) do
      case ids do
        [] ->
          outcome

        ids ->
          outcome =
            Enum.reduce(ids, outcome, fn id, outcome ->
              result = scan({:community, id}, filters)
              first_error([outcome, result])
            end)

          scan_communities(List.last(ids), filters, outcome)
      end
    end
  end

  defp scan(scope, filters) do
    [:mcp_parameter_error, :mcp_authorization_rate]
    |> Enum.map(&Observer.finding_scan(scope, &1, filters))
    |> first_error()
  end

  defp first_error(results) do
    Enum.find(results, {:ok, :pass}, &match?({:error, _}, &1))
  end
end
