defmodule GroupherServer.Jobs.CommunityLoggerRetention do
  @moduledoc """
  分批清理社区诊断事件和读取审计。

      Oban cron -> CMS.logger_prune -> 事件及审计表
  """
  use Oban.Worker, queue: :default, max_attempts: 3

  @doc """
  清理一个批次，仍有过期记录时稍后继续。

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    days = Application.fetch_env!(:groupher_server, :logger_retention_days)
    cutoff = DateTime.utc_now() |> DateTime.add(-days, :day)

    case GroupherServer.CMS.logger_prune(cutoff, 1000) do
      {:ok, %{more?: true}} -> {:snooze, 1}
      {:ok, %{more?: false}} -> {:ok, :pass}
      {:error, reason} -> {:error, reason}
    end
  end
end
