defmodule GroupherServer.Monitor.Findings.McpScheduler do
  @moduledoc """
  使用现有DetectorState按升序补算最近窗口，生产者尚未完成时不越过待补窗口。

      Cron -> 最近Attempt/成功窗口 -> 计算前覆盖水位 -> 同窗修订 -> 有界追平
  """
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Findings.{Window, Model.DetectorState}
  @max_windows 4

  def scan(scope, detector, latest, now) do
    {:ok, identity} = Window.identity(scope)

    state =
      Repo.one(
        from(s in DetectorState,
          where:
            s.environment == ^identity.environment and s.scope_key == ^identity.scope_key and
              s.detector == ^Atom.to_string(detector)
        )
      )

    previous = if state, do: state.attempt_until || state.completed_until
    until = if previous && DateTime.before?(previous, latest), do: previous, else: latest
    scan_window(scope, detector, until, latest, now, @max_windows)
  end

  defp scan_window(_scope, _detector, _until, _latest, _now, 0), do: {:ok, :bounded}

  defp scan_window(scope, detector, until, latest, now, windows_remaining) do
    # 必须在样本查询前取得证明；查询后的ACK不能追认此前读取已完整。
    report = Monitor.SourceHealth.read(:mcp, scope)
    cutoff = Enum.max([now, DateTime.add(DateTime.utc_now(:second), 1)], DateTime)
    opts = %{from: DateTime.add(until, -900), until: until, ingested_before: cutoff}
    {:ok, window} = Window.new(scope, opts)

    coverage = fn requested, :mcp ->
      case report do
        {:ok, health} ->
          case Monitor.Mcp.Health.coverage(health, requested) do
            {:ok, %{supported: true}} -> {:ok, :pass}
            _ -> {:error, :mcp_source_coverage_unavailable}
          end

        _ ->
          {:error, :mcp_source_coverage_unavailable}
      end
    end

    result = Monitor.Findings.scan(scope, detector, Map.put(opts, :coverage, coverage))
    complete = coverage.(window, :mcp) == {:ok, :pass}

    unrecoverable =
      case report do
        {:ok, health} ->
          since = health.local[:observed_since]
          producer_since = health.producer[:coverage_from]

          (since && DateTime.before?(window.from, since)) ||
            (producer_since && DateTime.before?(window.from, producer_since)) ||
            DateTime.before?(window.from, DateTime.add(now, -30, :day))

        _ ->
          false
      end

    if match?({:ok, _}, result) and (complete or unrecoverable) and
         DateTime.before?(until, latest) do
      scan_window(scope, detector, DateTime.add(until, 900), latest, now, windows_remaining - 1)
    else
      result
    end
  end
end
