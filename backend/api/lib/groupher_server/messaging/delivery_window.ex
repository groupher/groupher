defmodule GroupherServer.Messaging.DeliveryWindow do
  @moduledoc """
  隔离日/周窗口及静默合同，使用显式时区数据库和 UTC 秒，不读系统时钟。

      occurrence and local policy -> half-open UTC window -> eligible UTC time
  """

  @enforce_keys [:opens_at, :closes_at, :due_at]
  defstruct @enforce_keys

  @doc """
  为即时项目或日周窗口计算到期点。已结窗口的终点是下一窗口的下界。
  偏好修订和已结水位由调用方按同一排期范围提供。
  """
  def slot(:immediate, occurred, _policy, _database) when is_integer(occurred) do
    {:ok, occurred}
  end

  def slot(frequency, occurred, %{zone: zone, dispatch: %Time{}} = policy, database)
      when frequency in [:daily, :weekly] and is_integer(occurred) and is_binary(zone) do
    with {:ok, anchor} <- open_anchor(occurred, Map.get(policy, :closed_through, occurred)),
         {:ok, local} <- local_at(anchor, zone, database),
         {:ok, {date, span}} <- boundary_date(DateTime.to_date(local), frequency, policy),
         {:ok, candidate} <- wall_at(date, policy.dispatch, zone, database) do
      first = if candidate <= anchor, do: date, else: Date.add(date, -span)

      with {:ok, opens_at} <- wall_at(first, policy.dispatch, zone, database),
           {:ok, closes_at} <- wall_at(Date.add(first, span), policy.dispatch, zone, database) do
        {:ok, %__MODULE__{opens_at: opens_at, closes_at: closes_at, due_at: closes_at}}
      end
    end
  end

  def slot(_frequency, _occurred, _policy, _database), do: {:error, :invalid_schedule}

  @doc """
  复扫或调用前取到期点和当前时刻中的较晚者，再按当前静默与有效期复核。
  有效期右端不包含；静默解除不能使已过期项目变成可发。
  """
  def eligible_at(due, now, %{zone: zone, quiet: quiet, expires_at: expires_at}, database)
      when is_integer(due) and is_integer(now) and is_integer(expires_at) do
    case after_quiet(max(due, now), zone, quiet, database) do
      {:ok, earliest} when earliest < expires_at -> {:ok, earliest}
      {:ok, _earliest} -> {:error, :expired}
      {:error, _} = error -> error
    end
  end

  def eligible_at(_due, _now, _policy, _database), do: {:error, :invalid_schedule}

  defp open_anchor(occurred, cutoff) when is_integer(cutoff), do: {:ok, max(occurred, cutoff)}
  defp open_anchor(_occurred, _cutoff), do: {:error, :invalid_schedule}

  defp boundary_date(date, :daily, _policy), do: {:ok, {date, 1}}

  defp boundary_date(date, :weekly, %{weekday: weekday}) when weekday in 1..7 do
    {:ok, {Date.add(date, -Integer.mod(Date.day_of_week(date) - weekday, 7)), 7}}
  end

  defp boundary_date(_date, _frequency, _policy), do: {:error, :invalid_schedule}

  defp after_quiet(candidate, _zone, nil, _database), do: {:ok, candidate}

  defp after_quiet(candidate, zone, {%Time{} = starts, %Time{} = ends}, database) do
    case Time.compare(starts, ends) do
      :eq -> {:error, :invalid_schedule}
      :lt -> find_quiet_end(candidate, zone, starts, ends, 0, database)
      :gt -> find_quiet_end(candidate, zone, starts, ends, 1, database)
    end
  end

  defp after_quiet(_candidate, _zone, _quiet, _database), do: {:error, :invalid_schedule}

  defp find_quiet_end(candidate, zone, starts, ends, nights, database) do
    with {:ok, local} <- local_at(candidate, zone, database),
         date = DateTime.to_date(local),
         {:ok, current} <- quiet_end(candidate, date, zone, starts, ends, nights, database),
         {:ok, previous} <-
           quiet_end(candidate, Date.add(date, -nights), zone, starts, ends, nights, database) do
      {:ok, max(current, previous)}
    end
  end

  defp quiet_end(candidate, date, zone, starts, ends, nights, database) do
    with {:ok, starts_at} <- wall_at(date, starts, zone, database),
         {:ok, ends_at} <- wall_at(Date.add(date, nights), ends, zone, database) do
      {:ok, if(starts_at <= candidate and candidate < ends_at, do: ends_at, else: candidate)}
    end
  end

  defp local_at(seconds, zone, database) do
    with {:ok, utc} <- DateTime.from_unix(seconds),
         {:ok, local} <- DateTime.shift_zone(utc, zone, database) do
      {:ok, local}
    end
  end

  defp wall_at(date, time, zone, database) do
    case DateTime.from_naive(NaiveDateTime.new!(date, time), zone, database) do
      {:ok, at} -> {:ok, DateTime.to_unix(at)}
      {:gap, _before, first_valid} -> {:ok, DateTime.to_unix(first_valid)}
      {:ambiguous, first, _second} -> {:ok, DateTime.to_unix(first)}
      {:error, _} = error -> error
    end
  end
end
