defmodule GroupherServer.Monitor.Findings.ApiQuery do
  @moduledoc """
  API Detector 在一个 SELECT 的可见样本中同时计算判断与稳定证据。

      固定窗口 / 完成截止 -> 共享资格 -> 有界分组 -> 分组判断

  超过单次保护上限返回不可用，不截断分母。证据保存实际 UUID 引用，决定另存其真实整数身份。
  """
  require GroupherServer.Monitor.API.Eligibility
  import Ecto.Query
  alias GroupherServer.{Monitor, Passport, Repo}
  alias Monitor.API.{Coverage, Eligibility, Measurement, Query}
  alias Monitor.Findings.{ApiRules, Cursor, Snapshot, Window}
  alias Monitor.API.Model.Request
  alias Monitor.Access.Model.Event
  @limit 100_000

  @doc "按可信样本和未恢复问题的并集分页调度社区。"
  def community_page(after_id, size, now) do
    cutoff = DateTime.add(now, -1, :day)
    environment = Window.environment()

    requests =
      from(r in Request,
        where:
          r.environment == ^environment and r.community_id > ^after_id and
            r.occurred_at >= ^cutoff,
        select: %{community_id: r.community_id}
      )

    decisions =
      from(r in Event,
        where:
          r.environment == ^environment and r.mode == :api and r.community_id > ^after_id and
            r.inserted_at >= ^cutoff,
        select: %{community_id: r.community_id}
      )

    active =
      from(f in Monitor.Findings.Model.Finding,
        where:
          f.environment == ^environment and f.source == "api" and f.active and
            f.community_id > ^after_id,
        select: %{community_id: f.community_id}
      )

    ids = requests |> union(^decisions) |> union(^active)

    {:ok,
     Repo.all(
       from(r in subquery(ids), order_by: r.community_id, limit: ^size, select: r.community_id)
     )}
  end

  def detect(window, type, opts) do
    with {:ok, :pass} <- validate_window(window),
         {:ok, :pass} <- coverage(window, type, opts),
         {:ok, :pass} <- sample_coverage(window, type),
         {:ok, rows} <- samples(window, type) do
      actions =
        if type == :authorization do
          MapSet.new(["identity.read" | Passport.actions()])
        else
          MapSet.new()
        end

      groups =
        rows
        |> Enum.group_by(&group(type, &1.record, actions))
        |> Map.delete(nil)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map(fn {key, samples} -> judgement(type, key, samples) end)

      if length(groups) <= ApiRules.maximum_groups(type) do
        sample_count = Enum.sum(Enum.map(groups, & &1.sample_count))

        validity =
          cond do
            Enum.any?(groups, &(&1.outcome in [:hit, :recovered, :hold])) ->
              :valid

            Enum.any?(groups, &(&1.outcome == :unavailable)) or (groups == [] and rows != []) ->
              :unavailable

            true ->
              :insufficient
          end

        {:ok,
         %{
           groups: groups,
           policy: ApiRules.policy(),
           validity: validity,
           sample_count: sample_count
         }}
      else
        {:error, :api_group_limit_exceeded}
      end
    end
  end

  defp validate_window(window) do
    if DateTime.diff(window.until, window.from) == ApiRules.window_seconds() do
      {:ok, :pass}
    else
      {:error, :invalid_api_detector_window}
    end
  end

  defp coverage(window, type, opts) do
    if is_function(opts[:coverage], 2) do
      opts.coverage.(window, type)
    else
      source = if type == :authorization, do: :access, else: :api
      mode = if type == :authorization, do: :api

      with {:ok, signals} <- Coverage.read(source, window.scope, mode),
           {:ok, facts} <-
             Coverage.assess(signals, window.from, window.until, %{
               visible_until: window.ingested_before,
               retained_after: DateTime.add(DateTime.utc_now(:second), -30, :day)
             }),
           true <- facts.supported do
        {:ok, :pass}
      else
        _ -> {:error, :api_collection_unavailable}
      end
    end
  end

  defp sample_coverage(window, type) do
    snapshot = %{
      visible_until: window.ingested_before,
      retained_after: DateTime.add(DateTime.utc_now(:second), -30, :day)
    }

    with {:ok, gaps} <-
           Measurement.gaps(window.scope, %{after: window.from, before: window.until}, snapshot) do
      if gaps.total.pending > 0 or (type == :authorization and gaps.total.incomplete_access > 0) do
        {:error, :api_sample_coverage_incomplete}
      else
        {:ok, :pass}
      end
    end
  end

  defp samples(window, :authorization) do
    query =
      Query.scoped(window.scope, :decisions)
      |> where(
        [r],
        r.inserted_at >= ^window.from and r.inserted_at < ^window.until and
          r.inserted_at <= ^window.ingested_before
      )
      |> Eligibility.qualify(:authorization)

    case fetch(query) do
      {:ok, rows} -> {:ok, Enum.map(rows, &%{record: &1, eligible: true})}
      {:error, _} = error -> error
    end
  end

  defp samples(window, type) do
    query =
      Query.scoped(window.scope, :requests)
      |> where(
        [r],
        r.occurred_at >= ^window.from and r.occurred_at < ^window.until and
          not is_nil(r.completed_at) and r.completed_at < ^window.ingested_before
      )

    query =
      case type do
        :server -> select(query, [r], %{record: r, eligible: Eligibility.http_sample(r)})
        :execution -> select(query, [r], %{record: r, eligible: Eligibility.execution_sample(r)})
        :slow -> select(query, [r], %{record: r, eligible: Eligibility.duration_sample(r)})
      end

    fetch(query)
  end

  defp fetch(query) do
    rows = Repo.all(limit(query, ^(@limit + 1)))
    if length(rows) > @limit, do: {:error, :api_sample_limit_exceeded}, else: {:ok, rows}
  end

  defp group(:server, _, _), do: "all"

  defp group(:authorization, row, actions) do
    if MapSet.member?(actions, row.action), do: row.action
  end

  defp group(_, row, _) do
    if row.operation_type in ApiRules.operations(), do: row.operation_type
  end

  defp hit?(:server, row), do: row.status >= 500
  defp hit?(:execution, row), do: row.execution_status in ["partial_failed", "failed"]
  defp hit?(:authorization, row), do: row.result == "deny"
  defp hit?(:slow, row), do: row.duration_ms > ApiRules.slow_threshold_ms()

  defp judgement(type, key, samples) do
    invalid =
      Enum.any?(samples, fn %{record: row} ->
        case type do
          :execution -> row.status < 500 and row.execution_status in [nil, "unknown"]
          :slow -> is_nil(row.duration_ms) or row.duration_ms < 0
          _ -> false
        end
      end)

    rows = samples |> Enum.filter(&(&1.eligible == true)) |> Enum.map(& &1.record)
    hits = Enum.filter(rows, &hit?(type, &1))

    outcome =
      if invalid, do: :unavailable, else: ApiRules.outcome(type, length(hits), length(rows))

    base = %{
      source: "api",
      component: Atom.to_string(type),
      reason: key,
      outcome: outcome,
      sample_count: length(rows)
    }

    if outcome == :hit do
      Map.put(base, :candidate, candidate(type, key, hits, length(rows)))
    else
      base
    end
  end

  defp candidate(type, key, hits, total) do
    times = Enum.map(hits, &time/1)
    detected_at = DateTime.utc_now(:second) |> DateTime.to_iso8601()

    %{
      source: "api",
      component: Atom.to_string(type),
      reason: key,
      title: title(type) <> " · " <> key,
      occurrences: length(hits),
      ratio_ppm: div(length(hits) * 1_000_000, total),
      first_seen_at: Enum.min(times, DateTime),
      last_seen_at: Enum.max(times, DateTime),
      evidence_refs: Enum.map(hits, &reference/1),
      evidence_metadata:
        Map.new(hits, fn row ->
          {reference(row),
           %{
             "record_type" => if(type == :authorization, do: "decisions", else: "requests"),
             "record_id" => to_string(row.id),
             "detected_record" => Query.present(row),
             "detected_at" => detected_at
           }}
        end),
      metrics: %{
        "sample_count" => total,
        "minimum_sample" => ApiRules.minimum_sample(),
        "slow_threshold_ms" => ApiRules.slow_threshold_ms(),
        "impact_unit" => if(type == :authorization, do: "decisions", else: "requests"),
        "profile" => "controlled-local-v1"
      }
    }
  end

  defp title(:server), do: "API 服务端错误率异常"
  defp title(:execution), do: "API 执行失败率异常"
  defp title(:authorization), do: "API 字段授权拒绝率异常"
  defp title(:slow), do: "API 慢请求比例异常"
  defp time(%Request{} = row), do: row.occurred_at
  defp time(%Event{} = row), do: row.inserted_at
  defp reference(%Request{} = row), do: row.id

  defp reference(%Event{} = row) do
    {:ok, id} =
      Ecto.UUID.load(
        binary_part(
          :crypto.hash(:sha256, row.environment <> ":api-decision:" <> Integer.to_string(row.id)),
          0,
          16
        )
      )

    id
  end

  def evidence(scope, finding, opts) do
    type = if finding.component == "authorization", do: :decisions, else: :requests
    binding = {scope, Cursor.snapshot_token(finding)}

    with {:ok, position} <- Cursor.decode(binding, opts[:cursor]),
         {:ok, size} <- Snapshot.page_limit(opts) do
      ids =
        Enum.map(finding.evidence_refs, fn ref -> finding.evidence_metadata[ref]["record_id"] end)

      query = Query.scoped(scope, type)

      query =
        if type == :requests do
          where(query, [r], r.id in ^ids)
        else
          ids = Enum.map(ids, &String.to_integer/1)
          where(query, [r], r.id in ^ids)
        end

      at = if type == :requests, do: :occurred_at, else: :inserted_at
      retained = DateTime.add(DateTime.utc_now(:second), -30, :day)
      query = where(query, [r], field(r, ^at) >= ^retained)
      expired = Repo.aggregate(query, :count) < length(finding.evidence_refs)

      query =
        case position do
          nil ->
            query

          {_, time, id} ->
            where(query, [r], field(r, ^at) < ^time or (field(r, ^at) == ^time and r.id < ^id))
        end

      rows =
        query
        |> order_by([r], desc: field(r, ^at), desc: r.id)
        |> limit(^(size + 1))
        |> Repo.all()

      {entries, rest} = Enum.split(rows, size)
      last = List.last(entries)

      with {:ok, cursor} <- Cursor.encode(binding, last && {0, time(last), last.id}) do
        {:ok,
         %{
           entries: Enum.map(entries, &evidence_record(&1, finding)),
           has_next_page: rest != [],
           end_cursor: cursor,
           evidence_expired: expired or DateTime.before?(finding.first_seen_at, retained),
           retained_after: retained
         }}
      end
    end
  end

  defp evidence_record(row, finding) do
    saved = get_in(finding.evidence_metadata, [reference(row), "detected_record"])

    detected_at = get_in(finding.evidence_metadata, [reference(row), "detected_at"])
    {:ok, detected_at, _} = DateTime.from_iso8601(detected_at)

    Query.present(row)
    |> Map.put(:detected_record, restore_snapshot(saved))
    |> Map.put(:detected_at, detected_at)
    |> Map.put(:rechecked_at, DateTime.utc_now(:second))
  end

  defp restore_snapshot(saved) when is_map(saved) do
    fields =
      ~w(record_id record_type request_id occurred_at completed_at duration_ms status execution_status execution_error_count execution_error_classes operation_type root_field_count access_complete stage action result reason)a

    result =
      Map.new(fields, fn field ->
        value = Map.get(saved, Atom.to_string(field), Map.get(saved, field))
        {field, snapshot_value(field, value)}
      end)

    if is_binary(result.record_id) and result.record_type in [:requests, :decisions] and
         is_struct(result.occurred_at, DateTime) do
      result
    end
  end

  defp restore_snapshot(_), do: nil
  defp snapshot_value(:record_type, "requests"), do: :requests
  defp snapshot_value(:record_type, "decisions"), do: :decisions

  defp snapshot_value(field, value)
       when field in [:occurred_at, :completed_at] and is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, 0} -> datetime
      _ -> nil
    end
  end

  defp snapshot_value(_, value), do: value
end
