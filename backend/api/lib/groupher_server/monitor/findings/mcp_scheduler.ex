defmodule GroupherServer.Monitor.Findings.McpScheduler do
  @moduledoc """
  使用现有DetectorState按升序补算最近窗口，生产者尚未完成时不越过待补窗口。

      Cron -> 最近Attempt/成功窗口 -> 计算前覆盖水位 -> 同窗修订 -> 有界追平
  """
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Findings.{Window, Model.DetectorState}
  alias Monitor.Mcp.Model.Call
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

    {cursor, initial_report} =
      if state && state.scheduler_until do
        {state.scheduler_until, nil}
      else
        report = Monitor.SourceHealth.read(:mcp, scope)
        {initial_window(state, identity, latest, now, report), report}
      end

    cursor = sync_progress(state, cursor)

    cond do
      is_nil(state) and not match?({:ok, %{verified: true}}, initial_report) ->
        # 首次资格未知时不发布猜测窗口，否则Attempt/Completed也会固化错误下界。
        # 当前健康仍由SourceHealth和Summary表达；恢复后重新确定真实起点。
        {:ok, :source_unavailable}

      DateTime.after?(cursor, latest) ->
        {:ok, :pending_window}

      true ->
        scan_window(
          scope,
          detector,
          cursor,
          latest,
          now,
          @max_windows,
          state && state.scheduler_until,
          state && state.completed_ingested_before,
          initial_report
        )
    end
  end

  defp initial_window(state, identity, latest, now, report) do
    retained = DateTime.add(now, -30, :day)

    query =
      from(c in Call,
        where:
          c.environment == ^identity.environment and c.occurred_at >= ^retained and
            c.occurred_at < ^latest,
        select: min(c.occurred_at)
      )

    query =
      if identity.community_id do
        where(query, [c], c.community_id == ^identity.community_id)
      else
        query
      end

    first =
      case Repo.one(query) do
        nil -> latest
        at -> DateTime.from_unix!((div(DateTime.to_unix(at), 900) + 1) * 900)
      end

    # 可见样本可能先于更早在途批次入库。可信前沿所在半开窗仍必须等待。
    # 用真实水位而不是固定回退一窗；留存以外的未确认历史不阻塞当前追平。
    first =
      case report do
        {:ok,
         %{verified: true, producer: %{verified: true, covered_until: %DateTime{} = frontier}}} ->
          pending = DateTime.from_unix!((div(DateTime.to_unix(frontier), 900) + 1) * 900)
          retained_window = DateTime.from_unix!((div(DateTime.to_unix(retained), 900) + 1) * 900)
          Enum.max([Enum.min([first, pending], DateTime), retained_window], DateTime)

        _ ->
          first
      end

    sync_progress(state, first)
  end

  defp sync_progress(state, cursor) do
    progress =
      if state do
        Enum.reject([state.attempt_until, state.completed_until], &is_nil/1)
      else
        []
      end

    Enum.reduce(progress, cursor, fn at, bound ->
      second = DateTime.to_unix(at)
      aligned = DateTime.from_unix!(div(second + 899, 900) * 900)
      Enum.max([bound, aligned], DateTime)
    end)
  end

  # 只推进本次确实发布且仍为当前进度的游标；并发的新结果不能被旧Job倒写。
  defp save_cursor(scope, detector, window, %{result: :applied}, expected_cursor) do
    {:ok, identity} = Window.identity(scope)

    query =
      from(s in DetectorState,
        where:
          s.environment == ^identity.environment and s.scope_key == ^identity.scope_key and
            s.detector == ^Atom.to_string(detector) and s.attempt_status == "succeeded" and
            s.attempt_until == ^window.until and
            s.attempt_ingested_before == ^window.ingested_before and
            s.completed_until == ^window.until and
            s.completed_ingested_before == ^window.ingested_before and
            (is_nil(s.scheduler_until) or s.scheduler_until <= ^window.until)
      )

    query =
      if is_nil(expected_cursor) do
        where(query, [s], is_nil(s.scheduler_until))
      else
        where(query, [s], s.scheduler_until == ^expected_cursor)
      end

    case Repo.update_all(query, set: [scheduler_until: window.until]) do
      {1, _} -> true
      {0, _} -> false
    end
  end

  defp save_cursor(_, _, _, _, _), do: false

  defp scan_window(_scope, _detector, _until, _latest, _now, 0, _cursor, _cutoff, _report) do
    {:ok, :bounded}
  end

  defp scan_window(
         scope,
         detector,
         until,
         latest,
         now,
         windows_remaining,
         expected_cursor,
         previous_cutoff,
         initial_report
       ) do
    # 必须在样本查询前取得证明；查询后的ACK不能追认此前读取已完整。
    report = initial_report || Monitor.SourceHealth.read(:mcp, scope)
    # 同秒立即重试也必须是新修订，不能被秒精度旧cutoff判作已发布。
    next_revision = if previous_cutoff, do: DateTime.add(previous_cutoff, 1)

    cutoff =
      [now, DateTime.add(DateTime.utc_now(:second), 1), next_revision]
      |> Enum.reject(&is_nil/1)
      |> Enum.max(DateTime)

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

    published =
      case result do
        {:ok, value} -> save_cursor(scope, detector, window, value, expected_cursor)
        _ -> false
      end

    complete = coverage.(window, :mcp) == {:ok, :pass}

    unrecoverable =
      case report do
        {:ok, health} ->
          since = health.local[:observed_since]
          producer_since = health.producer[:coverage_from]

          permanent_loss =
            case Monitor.Mcp.Health.coverage(health, window) do
              {:ok, proof} ->
                Enum.any?(
                  proof.reasons,
                  &(&1 in [
                      :collection_failed,
                      :attribution_unavailable,
                      :health_history_truncated,
                      :retention_truncated
                    ])
                )

              _ ->
                false
            end

          permanent_loss || (since && DateTime.before?(window.from, since)) ||
            (producer_since && DateTime.before?(window.from, producer_since)) ||
            DateTime.before?(window.from, DateTime.add(now, -30, :day))

        _ ->
          false
      end

    if published and (complete or unrecoverable) and
         DateTime.before?(until, latest) do
      scan_window(
        scope,
        detector,
        DateTime.add(until, 900),
        latest,
        now,
        windows_remaining - 1,
        until,
        window.ingested_before,
        nil
      )
    else
      result
    end
  end
end
