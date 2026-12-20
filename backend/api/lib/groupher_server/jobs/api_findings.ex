defmodule GroupherServer.Jobs.ApiFindings do
  @moduledoc """
  每五分钟按固定迟到边界扫描平台与可信社区的四条 API 规则。

      Oban Cron -> API 共享窗口 -> 四个 Detector / 活跃社区并集
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: :infinity, states: :incomplete]

  alias GroupherServer.Monitor

  @doc """
  按当前UTC步长和迟到边界检测平台及有采集或活跃问题的社区。

  ## Examples

      GroupherServer.Jobs.ApiFindings.perform(%Oban.Job{args: %{}})

  该回调实际扫描四条API规则；只有全部范围检测完成才返回成功结果。
  """
  @impl Oban.Worker
  def perform(%Oban.Job{}), do: perform_at(DateTime.utc_now(:second))

  @doc """
  按指定 UTC 调度时刻执行同一生产检测路径。

  ## Examples

      GroupherServer.Jobs.ApiFindings.perform_at(DateTime.utc_now(:second))
  """
  def perform_at(%DateTime{} = now) do
    {:ok, schedule} = Monitor.api_finding_schedule()
    step = schedule.step_seconds

    until =
      now |> DateTime.add(-schedule.lateness_seconds) |> DateTime.to_unix()

    until = DateTime.from_unix!(div(until, step) * step)

    filters = %{
      from: DateTime.add(until, -schedule.window_seconds),
      until: until,
      ingested_before: now
    }

    communities(0, filters, scan(:global, filters))
  end

  defp communities(after_id, filters, result) do
    with {:ok, ids} <- Monitor.api_finding_communities(after_id, 50, filters.ingested_before) do
      case ids do
        [] ->
          result

        ids ->
          result =
            Enum.reduce(ids, result, fn id, acc ->
              first_error([acc, scan({:community, id}, filters)])
            end)

          communities(List.last(ids), filters, result)
      end
    end
  end

  defp scan(scope, filters) do
    [
      :api_server_error_rate,
      :api_execution_failure_rate,
      :api_authorization_rate,
      :api_slow_request
    ]
    |> Enum.map(&Monitor.finding_scan(scope, &1, filters))
    |> first_error()
  end

  defp first_error(results), do: Enum.find(results, {:ok, :pass}, &match?({:error, _}, &1))
end
