defmodule GroupherServer.Jobs.McpCallRetention do
  @moduledoc """
  定期删除超出 30 天窗口的托管 MCP 调用明细。

      Oban Cron -> McpCallRetention -> Observer.Mcp -> 到期调用清理
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  alias GroupherServer.Observer

  @doc """
  清理一个有界批次，仍有过期数据时继续。

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    cutoff = DateTime.add(DateTime.utc_now(), -30, :day)

    case Observer.mcp_calls_prune(cutoff, 1000) do
      {:ok, %{more?: true}} -> {:snooze, 1}
      {:ok, %{more?: false}} -> {:ok, :pass}
      {:error, reason} -> {:error, reason}
    end
  end
end
