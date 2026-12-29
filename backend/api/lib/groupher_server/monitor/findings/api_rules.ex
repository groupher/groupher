defmodule GroupherServer.Monitor.Findings.ApiRules do
  @moduledoc """
  API 四规则的受控本地验证参数；不声称完成生产流量校准。

      固定版本参数 -> 样本资格 -> 命中 / 恢复 / 中间区间
  """
  @policy %{step_seconds: 300, trigger_windows: 2, recovery_windows: 2, cooldown_seconds: 1800}
  @external_resource Path.expand(
                       "../../../../priv/monitor_operations.generated.json",
                       __DIR__
                     )
  @operations @external_resource
              |> File.read!()
              |> Jason.decode!()
              |> Map.keys()
              |> Enum.map(&Macro.underscore/1)
              |> Enum.map(&String.replace(&1, "/", "."))
              |> Enum.sort()
              |> List.insert_at(-1, "mixed")

  def maximum_groups(:server), do: 1
  def maximum_groups(:authorization), do: 64
  def maximum_groups(_), do: length(@operations)

  @doc """
  返回调度器使用的同版步长、窗口及迟到配置。

  ## Examples

      {:ok, schedule} = GroupherServer.Monitor.Findings.ApiRules.schedule()
      schedule.step_seconds
  """
  def schedule do
    {:ok,
     %{
       step_seconds: @policy.step_seconds,
       window_seconds: window_seconds(),
       lateness_seconds: lateness_seconds()
     }}
  end

  @doc "按下一新窗口的迟到边界、实际 Cron tick 和 Attempt 预算计算有效截止。"
  def fresh_until(%DateTime{} = completed_until) do
    {:ok, schedule} = schedule()
    eligible = DateTime.add(completed_until, schedule.step_seconds + schedule.lateness_seconds)
    plugins = Application.fetch_env!(:groupher_server, Oban) |> Keyword.fetch!(:plugins)
    {Oban.Plugins.Cron, options} = Enum.find(plugins, &match?({Oban.Plugins.Cron, _}, &1))

    {expression, _worker} =
      options
      |> Keyword.fetch!(:crontab)
      |> Enum.find(fn entry ->
        elem(entry, 1) == GroupherServer.Jobs.ApiFindings
      end)

    cron = Crontab.CronExpression.Parser.parse!(expression)
    {:ok, tick} = Crontab.Scheduler.get_next_run_date(cron, DateTime.to_naive(eligible))

    tick
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.add(GroupherServer.Monitor.Findings.Attempt.default_budget_seconds())
  end

  def policy, do: @policy
  def operations, do: @operations
  def minimum_sample, do: 30
  def slow_threshold_ms, do: 1000
  def window_seconds, do: 900
  def lateness_seconds, do: 120

  def thresholds(:server), do: {100_000, 20_000}
  def thresholds(:execution), do: {150_000, 30_000}
  def thresholds(:authorization), do: {200_000, 50_000}
  def thresholds(:slow), do: {250_000, 50_000}

  def outcome(type, numerator, denominator) when denominator >= 30 do
    {trigger, recover} = thresholds(type)
    ratio = div(numerator * 1_000_000, denominator)

    cond do
      ratio >= trigger -> :hit
      ratio <= recover -> :recovered
      true -> :hold
    end
  end

  def outcome(_, _, _), do: :insufficient
end
