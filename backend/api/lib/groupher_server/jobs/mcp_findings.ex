defmodule GroupherServer.Jobs.McpFindings do
  @moduledoc """
  周期计算托管 MCP 工具全局发现。

      Oban Cron -> McpFindings -> 两个 MCP Detector -> Findings Store
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  alias GroupherServer.Monitor

  @doc """
  使用已闭合15分钟计算窗分别发布两个 Detector，记录留存与计算窗独立。

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}), do: perform_at(DateTime.utc_now(:second))

  @doc """
  按指定 UTC 时刻调度真实覆盖与有界补算路径。

  ## Examples

      GroupherServer.Jobs.McpFindings.perform_at(DateTime.utc_now(:second))
  """
  def perform_at(%DateTime{} = now) do
    until = DateTime.from_unix!(div(DateTime.to_unix(now), 900) * 900)
    filters = %{until: until, from: DateTime.add(until, -900), ingested_before: now}

    scan_communities(0, filters, scan(:global, filters))
  end

  defp scan_communities(after_id, filters, outcome) do
    with {:ok, ids} <- Monitor.mcp_finding_communities(after_id, 50, filters.until) do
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
    |> Enum.map(&Monitor.mcp_finding_scan(scope, &1, filters.until, filters.ingested_before))
    |> first_error()
  end

  defp first_error(results) do
    Enum.find(results, {:ok, :pass}, &match?({:error, _}, &1))
  end
end
