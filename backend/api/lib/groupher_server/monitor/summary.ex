defmodule GroupherServer.Monitor.Summary do
  @moduledoc """
  来源摘要：当前活跃发现独立于运行统计窗口，最近发现最多三条。

      来源与时间窗 -> Gate -> 当前活跃问题及窗口运行统计 -> 来源摘要
  """
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.{Gate, Findings}
  alias Findings.{Runs, Window, Model.Finding}

  @finding_fields Finding.__schema__(:fields) --
                    [:evidence_metadata]

  def read(range, source, actor, facts, opts) when is_map(opts) do
    with {:ok, query} <- Gate.scope(Finding, range, source, {actor, facts}),
         {:ok, window} <- Window.new(range, opts),
         window = %{
           window
           | ingested_before:
               Enum.min([window.ingested_before, DateTime.utc_now(:second)], DateTime)
         },
         {:ok, runs} <- Runs.read(range, source, {actor, facts}),
         {:ok, health} <- health(range, source, opts),
         {:ok, runtime} <- runtime(range, source, actor, facts, opts, window, health) do
      active = where(query, [f], f.active == true)
      total = Repo.aggregate(active, :count)

      recent =
        Repo.all(
          from(f in active,
            order_by: [desc: f.last_seen_at, desc: f.finding_id],
            limit: 3,
            select: struct(f, ^@finding_fields)
          )
        )

      {:ok,
       %{
         source: source,
         active_total: total,
         recent_findings: Enum.map(recent, &finding/1),
         detector_runs: runs,
         runtime: runtime,
         source_health: public_health(health, window)
       }}
    end
  end

  defp public_health(report, window) do
    local = report.local

    failed =
      not is_nil(local[:last_failure_at]) and
        (is_nil(local[:last_success_at]) or
           not DateTime.before?(local.last_failure_at, local.last_success_at))

    unattributed =
      not is_nil(report.attribution_failure_at) and
        not DateTime.before?(report.attribution_failure_at, window.from)

    reason =
      report.topology_reason ||
        if(unattributed, do: :attribution_unavailable, else: if(failed, do: :collection_failed))

    producer_unavailable =
      case report[:producer] do
        %{state: "healthy"} -> false
        nil -> false
        _ -> true
      end

    %{
      state:
        if(not report.verified or failed or unattributed or producer_unavailable,
          do: :unavailable,
          else: local.state
        ),
      verified: report.verified,
      report_scope: report.report_scope,
      observed_since: local[:observed_since],
      last_failure_at: local[:last_failure_at],
      reason: reason
    }
  end

  defp health(range, source, opts) do
    case opts[:health] do
      provider when is_function(provider, 2) -> provider.(source, range)
      _ -> read_health(range, source, opts)
    end
  end

  defp read_health(range, "api", %{record_type: :decisions}) do
    Monitor.SourceHealth.read(:access, range, :api)
  end

  defp read_health(range, "api", _opts), do: Monitor.SourceHealth.read(:api, range)
  defp read_health(range, "logs", _opts), do: Monitor.Logs.Health.read(range)
  defp read_health(range, "mcp", _opts), do: Monitor.SourceHealth.read(:mcp, range)
  defp read_health(_, _, _), do: {:error, :invalid_monitor_source}

  defp finding(row) do
    row
    |> Map.from_struct()
    |> Map.drop([:__meta__, :environment, :scope_key])
    |> Map.put(:snapshot_token, Findings.Cursor.snapshot_token(row))
    |> Findings.Presentation.describe()
    |> Map.drop([
      :community_id,
      :evidence_refs,
      :evidence_metadata,
      :recurrence_snapshot,
      :history_until,
      :history_ingested_before
    ])
  end

  defp runtime(range, "api", actor, facts, opts, window, _health) do
    Monitor.API.Stats.read(
      range,
      actor,
      facts,
      opts
      |> Map.drop([:from, :until, :ingested_before])
      |> Map.merge(%{after: window.from, before: window.until})
      |> Map.put_new(:record_type, :requests)
    )
  end

  defp runtime(range, "logs", _actor, _facts, _opts, window, health) do
    visible_until = Enum.min([window.until, window.ingested_before], DateTime)

    query =
      from(e in Monitor.Logs.Model.Event,
        where:
          e.environment == ^window.environment and e.occurred_at >= ^window.from and
            e.occurred_at < ^visible_until and e.inserted_at <= ^window.ingested_before
      )

    metrics =
      scoped(query, range)
      |> select([e], %{
        total: count(),
        info: filter(count(), e.level == "info"),
        warning: filter(count(), e.level == "warning"),
        error: filter(count(), e.level == "error")
      })
      |> Repo.one()

    snapshot = %{
      visible_until: window.ingested_before,
      retained_after: DateTime.add(DateTime.utc_now(:second), -30, :day)
    }

    with {:ok, coverage} <-
           Monitor.API.Coverage.assess(health, window.from, window.until, snapshot) do
      {:ok, metrics |> Map.put(:coverage, coverage) |> Map.merge(runtime_window(window))}
    end
  end

  defp runtime(range, "mcp", _actor, _facts, _opts, window, health) do
    query =
      Monitor.Mcp.Query.scoped(%{
        window_start: window.from,
        window_end: Enum.min([window.until, window.ingested_before], DateTime),
        visible_until: window.ingested_before
      })

    with {:ok, metrics} <- Monitor.Mcp.Workflow.metrics(scoped(query, range)),
         {:ok, coverage} <- Monitor.Mcp.Health.coverage(health, window) do
      samples = metrics.succeeded + metrics.rejected + metrics.failed
      covered = coverage.supported

      ratio =
        if covered and samples > 0 do
          div(metrics.succeeded * 1_000_000, samples)
        end

      p95 =
        if covered and metrics.total > 0 do
          metrics.p95_duration_ms
        end

      {:ok,
       metrics
       |> Map.put(:coverage, coverage)
       |> Map.put(:success_samples, samples)
       |> Map.put(:success_ratio_ppm, ratio)
       |> Map.put(:p95_duration_ms, p95)
       |> Map.merge(runtime_window(window))}
    end
  end

  defp runtime(_, _, _, _, _, _, _), do: {:error, :invalid_monitor_source}
  defp scoped(query, :global), do: query
  defp scoped(query, {:community, id}), do: where(query, [row], row.community_id == ^id)

  defp runtime_window(window) do
    %{window_start: window.from, window_end: window.until, visible_until: window.ingested_before}
  end
end
