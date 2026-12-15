defmodule GroupherServer.Jobs.McpQuotaCleanup do
  @moduledoc """
  定期回收长期闲置的 MCP 额度桶。

      Oban Cron -> Quota.prune/0 -> 删除空闲额度桶

  """

  use Oban.Worker, queue: :default, unique: [period: :infinity, states: :incomplete]

  alias GroupherServerWeb.McpGraphql.Quota

  @doc """
  回收一批额度桶，满批时由 Oban 稍后续跑。

  ## Examples

      Oban.insert(GroupherServer.Jobs.McpQuotaCleanup.new(%{}))
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    case Quota.prune() do
      {:ok, 1000} -> {:snooze, 1}
      {:ok, count} -> {:ok, count}
    end
  end
end
