defmodule GroupherServer.Monitor.Findings.ApiRules do
  @moduledoc """
  API 四规则的受控本地验证参数；不声称完成生产流量校准。

      固定版本参数 -> 样本资格 -> 命中 / 恢复 / 中间区间
  """
  @policy %{step_seconds: 300, trigger_windows: 2, recovery_windows: 2, cooldown_seconds: 1800}
  @operations ["query.analysis_trends_overview", "mixed"]

  def maximum_groups(:server), do: 1
  def maximum_groups(:authorization), do: 64
  def maximum_groups(_), do: 2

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
