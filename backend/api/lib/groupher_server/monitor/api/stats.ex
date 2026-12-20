defmodule GroupherServer.Monitor.API.Stats do
  @moduledoc """
  在与列表相同的授权、筛选和快照内返回 API 运行统计与趋势。

      已授权选集 -> 资格聚合 / 覆盖 -> 版本复核 -> 请求或阶段指标
  """
  alias GroupherServer.Monitor
  alias Monitor.API.{Buckets, Coverage, Measurement, Presentation, Snapshot, Workflow}

  @default_slow_threshold_ms 1000

  @doc "读取当前选定来源的指标；错误只影响监控读取，不改变业务请求结果。"
  def read(range, actor, facts, opts) do
    with {:ok, selection} <-
           Workflow.selection(range, actor, facts, Map.drop(opts, [:buckets, :slow_threshold_ms])),
         {:ok, threshold} <- threshold(opts[:slow_threshold_ms]),
         {:ok, buckets} <- Buckets.normalize(opts[:buckets], selection.filters),
         {:ok, signals} <- signals(selection.filters.record_type, range),
         version = Snapshot.version(selection.query),
         {:ok, :pass} <- Snapshot.unchanged(selection.snapshot.version, version.version),
         {:ok, gaps} <-
           Measurement.gaps(
             range,
             selection.filters,
             selection.snapshot,
             buckets,
             selection.user_id
           ),
         {:ok, coverage} <-
           Coverage.assess(
             signals,
             selection.filters.after,
             selection.filters.before,
             selection.snapshot
           ),
         {:ok, metrics, bucket_values} <-
           measure(selection.query, selection.filters.record_type, threshold, buckets),
         {:ok, metrics} <- present(selection.filters.record_type, metrics, coverage, gaps.total),
         {:ok, points} <-
           points(
             buckets,
             bucket_values,
             signals,
             selection.filters.record_type,
             gaps,
             selection.snapshot
           ),
         {:ok, :pass} <-
           Snapshot.unchanged(version.version, Snapshot.version(selection.query).version),
         {:ok, token} <-
           Snapshot.encode(selection.binding, %{selection.snapshot | version: version.version}) do
      {:ok,
       Map.merge(metrics, %{
         record_type: selection.filters.record_type,
         buckets: points,
         slow_threshold_ms: threshold,
         snapshot_token: token,
         window_start: selection.filters.after,
         window_end: selection.filters.before,
         visible_until: selection.snapshot.visible_until,
         retained_after: selection.snapshot.retained_after
       })}
    end
  rescue
    _ ->
      :telemetry.execute([:groupher, :monitor, :query], %{count: 1}, %{
        source: :api,
        result: :failure
      })

      {:error, :api_statistics_unavailable}
  end

  defp signals(:requests, range), do: Coverage.read(:api, range)
  defp signals(:decisions, range), do: Coverage.read(:access, range, :api)

  defp measure(query, :requests, threshold, buckets) do
    with {:ok, result} <- Measurement.requests(query, threshold),
         {:ok, points} <- Measurement.request_buckets(query, buckets, threshold) do
      {:ok, result, points}
    end
  end

  defp measure(query, :decisions, _, buckets) do
    with {:ok, result} <- Measurement.decisions(query),
         {:ok, points} <- Measurement.decision_buckets(query, buckets) do
      {:ok, result, points}
    end
  end

  defp present(:requests, metrics, coverage, gaps) do
    Presentation.requests(metrics, coverage, gaps)
  end

  defp present(:decisions, metrics, coverage, gaps) do
    Presentation.decisions(metrics, coverage, gaps)
  end

  defp points(buckets, _, _, _, _, _) when length(buckets) < 2, do: {:ok, []}

  defp points(buckets, values, signals, type, gaps, snapshot) do
    result =
      Enum.map(buckets, fn {bucket, index} ->
        {:ok, coverage} =
          Coverage.assess(signals, bucket.window_start, bucket.window_end, snapshot)

        empty = if type == :requests, do: Measurement.empty_requests(), else: []
        raw = Map.get(values, index, empty)
        missing = Map.get(gaps.buckets, index, %{pending: 0, incomplete_access: 0})
        {:ok, metrics} = present(type, raw, coverage, missing)

        %{
          window_start: bucket.window_start,
          window_end: bucket.window_end,
          total: if(metrics.coverage.supported, do: metrics.total),
          observed_total: metrics.total,
          metrics: metrics
        }
      end)

    {:ok, result}
  end

  defp threshold(nil), do: {:ok, @default_slow_threshold_ms}
  defp threshold(value) when is_integer(value) and value in 0..2_147_483_647, do: {:ok, value}
  defp threshold(_), do: {:error, :invalid_api_slow_threshold}
end
