defmodule GroupherServer.Analysis.ArticleInsights.Calendar do
  @moduledoc """
  同一套 UTC 日历用于范围校验、动作分桶与期末取值。周从星期一开始。

      [from, to) + interval -> 已校验的周期边界 -> 输出点
  """
  alias Helper.Datetime
  @limits %{hour: 720, day: 366, week: 104, month: 60, year: 5}

  @doc "检查请求的 UTC 自然周期范围和输出上限。"
  def range(opts) do
    interval = Keyword.get(opts, :interval, :hour)
    now = DateTime.utc_now(:second)

    with {:ok, limit} <- Map.fetch(@limits, interval) do
      to = Keyword.get(opts, :to, floor(now, interval))
      from = Keyword.get(opts, :from, default_from(to, interval))
      normalize(from, to, interval, limit)
    else
      :error -> {:error, :invalid_insights_interval}
    end
  end

  defp default_from(%DateTime{} = to, :hour), do: DateTime.add(to, -48, :hour)
  defp default_from(%DateTime{} = to, interval), do: shift(to, interval, -1)
  defp default_from(_to, _interval), do: nil

  defp normalize(%DateTime{} = from, %DateTime{} = to, interval, limit) do
    first = floor(from, interval)
    last = range_end(to, interval)

    cond do
      not DateTime.after?(to, from) ->
        {:error, :invalid_insights_range}

      interval != :hour and
          (DateTime.compare(first, from) != :eq or DateTime.compare(last, to) != :eq) ->
        {:error, :insights_unaligned_range}

      DateTime.after?(last, shift(first, interval, limit)) ->
        {:error, :insights_range_too_large}

      true ->
        {:ok, %{from: first, to: last, interval: interval}}
    end
  end

  defp normalize(_, _, _, _), do: {:error, :invalid_insights_range}

  defp range_end(to, :hour) do
    start = floor(to, :hour)
    if DateTime.compare(start, to) == :eq, do: start, else: shift(start, :hour, 1)
  end

  defp range_end(to, interval), do: floor(to, interval)

  @doc "枚举闭开区间内的各周期起点。"
  def buckets(%{from: first, to: last} = range) do
    interval = Map.get(range, :interval, :hour)

    Stream.unfold(first, fn start ->
      if DateTime.before?(start, last), do: {start, shift(start, interval, 1)}
    end)
    |> Enum.to_list()
  end

  @doc "取指标归属的自然周期起点。"
  def floor(time, :hour) do
    DateTime.from_unix!(Integer.floor_div(DateTime.to_unix(time), 3600) * 3600)
  end

  def floor(time, :day), do: Datetime.beginning_of_day(time)

  def floor(time, :week) do
    day = DateTime.to_date(time)
    Datetime.beginning_of_day(Date.beginning_of_week(day))
  end

  def floor(time, :month) do
    time |> DateTime.to_date() |> Date.beginning_of_month() |> Datetime.beginning_of_day()
  end

  def floor(time, :year), do: Date.new!(time.year, 1, 1) |> Datetime.beginning_of_day()

  @doc "从周期边界移动整数个周期，月份和年份按日历计算。"
  def shift(time, :hour, n), do: DateTime.add(time, n, :hour)
  def shift(time, :day, n), do: DateTime.add(time, n, :day)
  def shift(time, :week, n), do: DateTime.add(time, n * 7, :day)
  def shift(time, :month, n), do: DateTime.shift(time, month: n)
  def shift(time, :year, n), do: DateTime.shift(time, year: n)
end
