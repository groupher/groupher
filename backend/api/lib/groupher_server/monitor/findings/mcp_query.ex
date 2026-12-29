defmodule GroupherServer.Monitor.Findings.McpQuery do
  @moduledoc """
  按与 Traces 一致的调用范围计算 MCP 检测统计及证据。

      固定窗口 -> Monitor.Mcp.Query -> 统计或样本
  """
  import Ecto.Query

  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Findings.{Cursor, ReleaseReview, Snapshot, Window}
  alias Monitor.Findings.Model.{DetectorState, Finding}
  alias Monitor.Mcp.Model.Call
  alias Monitor.Mcp.Query

  @doc "受控规则测试可注入覆盖读取；实际扫描必须核验 Collector 与生产者完整窗口。"
  def qualify(result, window, options) do
    coverage = options[:coverage]

    qualified =
      if is_function(coverage, 2) do
        coverage.(window, :mcp)
      else
        with {:ok, report} <- Monitor.SourceHealth.read(:mcp, window.scope),
             {:ok, %{supported: true}} <- Monitor.Mcp.Health.coverage(report, window) do
          {:ok, :pass}
        else
          _ -> {:error, :mcp_source_coverage_unavailable}
        end
      end

    case qualified do
      {:ok, :pass} ->
        result

      _ ->
        %{
          result
          | validity: :unavailable,
            groups:
              Enum.map(result.groups, fn group ->
                group |> Map.delete(:candidate) |> Map.put(:outcome, :unavailable)
              end)
        }
    end
  end

  @doc "分页列出观测窗口中有可信社区的调用和仍然活跃的社区发现。"
  def community_page(after_id, limit, now) do
    {:ok, identity} = Window.identity(:global)
    threshold = DateTime.add(now, -30, :day)

    calls =
      from(c in Call,
        where:
          c.environment == ^identity.environment and c.community_id > ^after_id and
            c.occurred_at >= ^threshold,
        select: c.community_id
      )

    active =
      from(f in Finding,
        where:
          f.environment == ^identity.environment and f.source == "mcp" and
            f.community_id > ^after_id and f.active,
        select: f.community_id
      )

    scheduled =
      from(s in DetectorState,
        where:
          s.environment == ^identity.environment and s.community_id > ^after_id and
            s.detector in ["mcp_parameter_error", "mcp_authorization_rate"],
        select: s.community_id
      )

    ids = calls |> union(^active) |> union(^scheduled)

    {:ok,
     Repo.all(
       from(id in subquery(ids),
         select: id.community_id,
         order_by: id.community_id,
         limit: ^limit
       )
     )}
  end

  @doc "返回当前已授权范围内两类 MCP 检测均成功时，较早的成功时间。"
  def latest_analysis(scope) do
    with {:ok, identity} <- Window.identity(scope) do
      query =
        from(state in DetectorState,
          where:
            state.environment == ^identity.environment and state.scope_key == ^identity.scope_key,
          where: state.detector in ["mcp_parameter_error", "mcp_authorization_rate"],
          select: {count(state.succeeded_at), min(state.succeeded_at)}
        )

      case Repo.one(query) do
        {2, succeeded_at} -> {:ok, succeeded_at}
        _ -> {:ok, nil}
      end
    end
  end

  @doc "统计各工具在指定窗口的调用量和参数错误分组。"
  def parameter_groups(%Window{} = window) do
    scoped = Query.scoped(filters(window))

    # 一条语句读取所有分组；分子与工具分母共享 PostgreSQL statement snapshot。
    measured =
      scoped
      |> group_by([call], [
        call.tool,
        call.result,
        call.failure_stage,
        call.failure_field,
        call.error_code
      ])
      |> select([call], %{
        tool: call.tool,
        result: call.result,
        stage: call.failure_stage,
        field: call.failure_field,
        code: call.error_code,
        occurrences: count(),
        users: count(call.login, :distinct),
        communities: count(call.community_id, :distinct),
        unknown_users: filter(count(), is_nil(call.login)),
        unknown_communities: filter(count(), is_nil(call.community_id)),
        first: min(call.occurred_at),
        last: max(call.occurred_at),
        sample: fragment("min(?::text)", call.call_id),
        refs: fragment("array_agg(?::text)", call.call_id)
      })
      |> Repo.all()

    totals =
      Enum.reduce(measured, %{}, fn group, acc ->
        Map.update(acc, group.tool, group.occurrences, &(&1 + group.occurrences))
      end)

    current =
      measured
      |> Enum.filter(
        &(&1.result == "rejected" and &1.stage == "parameter" and not is_nil(&1.code))
      )
      |> Enum.map(&Map.put(&1, :total, Map.fetch!(totals, &1.tool)))

    identities = MapSet.new(current, &{&1.tool, &1.field, &1.code})

    historical =
      Repo.all(
        from(f in Finding,
          where:
            f.environment == ^window.environment and f.scope_key == ^window.scope_key and
              f.detector == "mcp_parameter_error"
        )
      )

    missing =
      historical
      |> Enum.filter(&is_binary((&1.metrics || %{})["error_code"]))
      |> Enum.reject(fn f ->
        MapSet.member?(
          identities,
          {f.component, f.metrics["failure_field"], f.metrics["error_code"]}
        )
      end)
      |> Enum.map(fn f ->
        %{
          tool: f.component,
          field: f.metrics["failure_field"],
          code: f.metrics["error_code"],
          total: Map.get(totals, f.component, 0),
          occurrences: 0
        }
      end)

    %{groups: current ++ missing, sample_count: Enum.sum(Map.values(totals)), tool_totals: totals}
  end

  @doc "统计各工具已进入业务请求的终态与实际授权拒绝。"
  def authorization_groups(%Window{} = window, tools \\ nil) do
    window
    |> filters()
    |> Query.scoped()
    |> restrict_tools(tools)
    |> where(
      [call],
      call.result != "unknown" and
        (is_nil(call.failure_stage) or
           call.failure_stage in ["authorization", "quota", "execution"])
    )
    |> group_by([call], call.tool)
    |> select([call], %{
      tool: call.tool,
      total: count(),
      occurrences:
        filter(count(), call.failure_stage == "authorization" and call.result == "rejected"),
      users:
        filter(
          count(call.login, :distinct),
          call.failure_stage == "authorization" and call.result == "rejected"
        ),
      communities:
        filter(
          count(call.community_id, :distinct),
          call.failure_stage == "authorization" and call.result == "rejected"
        ),
      unknown_users:
        filter(
          count(),
          call.failure_stage == "authorization" and call.result == "rejected" and
            is_nil(call.login)
        ),
      unknown_communities:
        filter(
          count(),
          call.failure_stage == "authorization" and call.result == "rejected" and
            is_nil(call.community_id)
        ),
      first:
        filter(
          min(call.occurred_at),
          call.failure_stage == "authorization" and call.result == "rejected"
        ),
      last:
        filter(
          max(call.occurred_at),
          call.failure_stage == "authorization" and call.result == "rejected"
        ),
      refs:
        filter(
          fragment("array_agg(?::text)", call.call_id),
          call.failure_stage == "authorization" and call.result == "rejected"
        ),
      sample:
        filter(
          fragment("min(?::text)", call.call_id),
          call.failure_stage == "authorization" and call.result == "rejected"
        )
    })
    |> Repo.all()
    |> Map.new(&{&1.tool, &1})
  end

  defp restrict_tools(query, nil), do: query
  defp restrict_tools(query, tools), do: where(query, [call], call.tool in ^tools)

  @doc "按相同来源分组和检测快照读取脱敏证据。"
  def evidence(scope, finding, options, dimensions) do
    {:ok, identity} = Window.identity(scope)
    requested = Map.take(options, [:login, :community_slug, :request_id])
    mode = evidence_mode(options)
    {window_end, visible_until, release} = evidence_bounds(finding, mode)

    binding =
      {identity, finding.finding_id, finding.status_version, finding.detector_version, mode,
       finding.window_from, window_end, visible_until, release, requested,
       evidence_members(finding, mode), evidence_complete?(finding, mode)}

    retained_after = DateTime.add(DateTime.utc_now(), -30, :day)
    window_start = latest(retained_after, finding.window_from)

    with {:ok, position} <- Cursor.decode(binding, options[:cursor]),
         {:ok, limit} <- Snapshot.page_limit(options) do
      rows =
        dimensions
        |> Map.merge(requested)
        |> Map.merge(%{
          tool: finding.component,
          community_id: identity.community_id,
          result: "rejected",
          mcp_release: release,
          window_start: window_start,
          window_end: window_end,
          visible_until: visible_until
        })
        |> Query.scoped()
        |> supplemental_history(finding, mode, visible_until)
        |> snapshot_members(finding, mode)
        |> after_position(position)
        |> order_by([call], desc: call.occurred_at, desc: call.call_id)
        |> limit(^(limit + 1))
        |> Repo.all()

      {entries, rest} = Enum.split(rows, limit)
      last = List.last(entries)

      with {:ok, cursor} <- Cursor.encode(binding, last && {0, last.occurred_at, last.call_id}) do
        {:ok,
         %{
           entries: entries,
           window_start: window_start,
           window_end: window_end,
           visible_until: visible_until,
           mcp_release: release,
           has_next_page: rest != [],
           end_cursor: cursor,
           evidence_expired: evidence_expired?(finding, mode, retained_after),
           evidence_complete: evidence_complete?(finding, mode),
           retained_after: retained_after
         }}
      end
    end
  end

  defp evidence_complete?(_finding, :history), do: false

  defp evidence_complete?(finding, :recurrence) do
    finding.recurrence_snapshot["evidence_completeness"] == "complete"
  end

  defp evidence_complete?(finding, :original) do
    finding.evidence_metadata["evidence_completeness"] == "complete"
  end

  defp snapshot_members(query, _finding, :history), do: query

  defp snapshot_members(query, finding, mode) do
    refs = evidence_members(finding, mode)

    where(query, [call], call.call_id in ^refs)
  end

  defp evidence_members(_finding, :history), do: []

  defp evidence_members(finding, :recurrence) do
    Enum.sort(finding.recurrence_snapshot["evidence_refs"])
  end

  defp evidence_members(finding, :original), do: Enum.sort(finding.evidence_refs)

  defp evidence_mode(%{history: true}), do: :history
  defp evidence_mode(%{review: true}), do: :recurrence
  defp evidence_mode(_), do: :original

  defp evidence_bounds(finding, :history) do
    {finding.history_until || finding.window_until,
     finding.history_ingested_before || finding.ingested_before, nil}
  end

  defp evidence_bounds(finding, :recurrence) do
    {finding.window_until, finding.ingested_before, finding.recurrence_release}
  end

  defp evidence_bounds(finding, :original) do
    {finding.window_until, finding.ingested_before, finding.evidence_metadata["mcp_release"]}
  end

  defp supplemental_history(query, finding, :history, visible_until) do
    closed_before = DateTime.add(finding.disposition_at, 1, :second)
    old_releases = ReleaseReview.old_releases(finding, visible_until)

    query
    |> where(
      [call],
      call.occurred_at < ^closed_before or call.mcp_release == ^finding.disposition_release or
        call.mcp_release in subquery(old_releases)
    )
    |> exclude_original_evidence(finding)
  end

  defp supplemental_history(query, _, _, _), do: query

  defp exclude_original_evidence(query, finding) do
    release = finding.evidence_metadata["mcp_release"]

    original_release =
      if release do
        dynamic([call], fragment("? IS NOT DISTINCT FROM ?", call.mcp_release, ^release))
      else
        dynamic(true)
      end

    exclusion =
      dynamic(
        [call],
        call.occurred_at >= ^finding.window_until or call.inserted_at > ^finding.ingested_before or
          not (^original_release)
      )

    where(query, ^exclusion)
  end

  defp evidence_expired?(finding, :history, retained_after) do
    DateTime.before?(finding.window_from, retained_after)
  end

  defp evidence_expired?(finding, mode, retained_after) do
    if DateTime.before?(finding.window_from, retained_after) do
      refs = evidence_members(finding, mode)

      retained =
        Query.scoped(%{
          window_start: retained_after,
          window_end: finding.window_until,
          visible_until: finding.ingested_before,
          community_id: finding.community_id
        })
        |> where([call], call.call_id in ^refs)
        |> Repo.aggregate(:count)

      retained < length(refs)
    else
      false
    end
  end

  @doc "生成 MCP 来源的稳定发现候选。"
  def candidate(group, reason, title, measurements) do
    %{
      source: "mcp",
      component: group.tool,
      reason: reason,
      title: title,
      occurrences: group.occurrences,
      ratio_ppm: ratio(group.occurrences, group.total),
      metrics:
        Map.merge(measurements, %{
          "tool_calls" => group.total,
          "affected_users" => group.users,
          "affected_communities" => group.communities,
          "unknown_users" => group.unknown_users,
          "unknown_communities" => group.unknown_communities
        }),
      evidence_metadata: %{"evidence_completeness" => "complete"},
      evidence_refs: group.refs,
      first_seen_at: DateTime.truncate(group.first, :second),
      last_seen_at: DateTime.truncate(group.last, :second)
    }
  end

  @doc "将调用占比表达为整数百万分比，避免在临界值上依赖浮点舍入。"
  def ratio(numerator, denominator), do: div(numerator * 1_000_000, denominator)

  defp filters(%Window{} = window) do
    %{
      window_start: window.from,
      window_end: window.until,
      visible_until: window.ingested_before,
      community_id: window.community_id
    }
  end

  defp latest(first, second) do
    if DateTime.after?(first, second), do: first, else: second
  end

  defp after_position(query, nil), do: query

  defp after_position(query, {_rank, time, id}) do
    where(
      query,
      [call],
      call.occurred_at < ^time or (call.occurred_at == ^time and call.call_id < ^id)
    )
  end
end
