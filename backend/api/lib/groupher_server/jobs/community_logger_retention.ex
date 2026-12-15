defmodule GroupherServer.Jobs.CommunityLoggerRetention do
  @moduledoc """
  分批清理社区诊断事件和读取审计。

      Oban cron -> Observer -> 事件及审计表
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  @doc """
  清理一个批次，仍有过期记录时稍后继续。

  ## Examples

      perform(%Oban.Job{})
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    now = DateTime.utc_now()
    event_days = Application.fetch_env!(:groupher_server, :logger_retention_days)
    audit_days = Application.fetch_env!(:groupher_server, :logger_read_audit_retention_days)
    event_cutoff = DateTime.add(now, -event_days, :day)
    audit_cutoff = DateTime.add(now, -audit_days, :day)

    case GroupherServer.Observer.diagnostics_prune(event_cutoff, audit_cutoff, 1000) do
      {:ok, %{more?: true}} -> {:snooze, 1}
      {:ok, %{more?: false}} -> {:ok, :pass}
      {:error, reason} -> {:error, reason}
    end
  end
end
