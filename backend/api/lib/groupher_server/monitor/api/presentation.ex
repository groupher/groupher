defmodule GroupherServer.Monitor.API.Presentation do
  @moduledoc """
  分离已观测计数、指标样本和覆盖资格。未知比例不补为零。

      原始聚合 + 采集覆盖 -> 独立比率、P95 和阶段展示
  """
  alias GroupherServer.Monitor
  alias Monitor.API.Eligibility

  @doc "分别评估传输、执行和耗时，不用一个成功枚举代替三个维度。"
  def requests(metrics, coverage, gaps) do
    coverage = data_coverage(coverage, if(gaps.pending > 0, do: [:incomplete_requests], else: []))
    common = if gaps.pending > 0, do: [:incomplete_requests], else: []

    http =
      common ++ if(metrics.http_samples < metrics.total, do: [:unknown_http_status], else: [])

    execution =
      common ++
        if(metrics.execution_unknown_samples > 0, do: [:unknown_execution_result], else: [])

    duration =
      common ++ if(metrics.duration_samples < metrics.total, do: [:missing_duration], else: [])

    {:ok, server} = rate(metrics.server_errors, metrics.http_samples, coverage, http)

    {:ok, execution_rate} =
      rate(metrics.execution_failures, metrics.execution_samples, coverage, execution)

    {:ok, slow} = rate(metrics.slow_requests, metrics.duration_samples, coverage, duration)

    {:ok,
     Map.merge(metrics, %{
       server_error_rate: server,
       execution_failure_rate: execution_rate,
       slow_request_rate: slow,
       p95_duration_ms: if(coverage.supported and duration == [], do: metrics.p95_duration_ms),
       coverage: coverage,
       stages: [],
       authorization_rate: nil
     })}
  end

  @doc "只有根字段允许和拒绝完整时计算该阶段比例，渠道拒绝单列。"
  def decisions(rows, coverage, gaps) do
    unknown = Enum.any?(rows, &is_nil(&1.stage))

    extra =
      []
      |> add(gaps.pending > 0, :incomplete_requests)
      |> add(gaps.incomplete_access > 0, :incomplete_field_decisions)
      |> add(unknown, :unknown_stage)

    coverage = data_coverage(coverage, extra)
    numerator = Enum.sum(Enum.map(rows, & &1.authorization_denied))
    denominator = Enum.sum(Enum.map(rows, & &1.authorization_samples))
    {:ok, metric} = rate(numerator, denominator, coverage, extra)

    stages =
      rows
      |> Enum.group_by(& &1.stage)
      |> Enum.sort_by(fn {stage, _} -> stage || "unknown" end)
      |> Enum.map(fn {stage, entries} ->
        allowed = Enum.sum(Enum.map(entries, & &1.allowed))
        denied = Enum.sum(Enum.map(entries, & &1.denied))

        {:ok, rate} =
          if stage == "field_authorization" do
            rate(denied, allowed + denied, coverage, extra)
          else
            rate(denied, allowed + denied, coverage, [:denied_only_stage])
          end

        %{
          stage: stage,
          total: Enum.sum(Enum.map(entries, & &1.total)),
          allowed: allowed,
          denied: denied,
          rejection_rate: rate
        }
      end)

    {:ok,
     %{
       total: Enum.sum(Enum.map(rows, & &1.total)),
       allowed: Enum.sum(Enum.map(rows, & &1.allowed)),
       denied: Enum.sum(Enum.map(rows, & &1.denied)),
       authorization_rate: metric,
       stages: stages,
       coverage: coverage,
       p95_duration_ms: nil,
       server_error_rate: nil,
       execution_failure_rate: nil,
       slow_request_rate: nil
     }}
  end

  @doc "输出观测到的样本数，只有资格可靠且分母非零才输出比例。"
  def rate(numerator, denominator, coverage, extra) do
    reasons = Enum.uniq(coverage.reasons ++ extra)
    supported = coverage.supported and reasons == []
    {:ok, ppm} = Eligibility.ratio(numerator, denominator)

    state =
      cond do
        not supported -> :unavailable
        denominator == 0 -> :no_samples
        true -> :available
      end

    {:ok,
     %{
       numerator: numerator,
       denominator: denominator,
       ratio_ppm: if(supported, do: ppm),
       state: state,
       reasons: reasons
     }}
  end

  defp data_coverage(coverage, []), do: coverage

  defp data_coverage(coverage, reasons) do
    %{
      coverage
      | supported: false,
        state: if(coverage.supported, do: :partial, else: coverage.state),
        reasons: Enum.uniq(coverage.reasons ++ reasons)
    }
  end

  defp add(reasons, true, reason), do: reasons ++ [reason]
  defp add(reasons, false, _), do: reasons
end
