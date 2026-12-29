defmodule GroupherServer.Monitor.Findings.ReleaseReview do
  @moduledoc """
  在同一调用口径下比较发布版本，并找出需要人工复核的新版本证据。

      已授权发现和固定窗口 -> 按托管发布版本聚合 -> 对照结果或待复核快照
  """
  import Ecto.Query

  alias GroupherServer.{Monitor, Repo}

  alias Monitor.Findings.{
    McpAuthorizationRate,
    McpParameterError,
    McpQuery,
    Window
  }

  alias Monitor.Mcp.Query

  @review_group_types %{
    finding_id: Ecto.UUID,
    tool: :string,
    start_at: :utc_datetime,
    failure_field: :string,
    error_code: :string,
    disposition_release: :string
  }

  @retention_days 30
  @identifier ~r/\A[A-Za-z0-9_.-]{1,100}\z/

  @doc "校验管控端使用的托管发布版本标识。"
  def valid_release?(release), do: is_binary(release) and Regex.match?(@identifier, release)

  @doc "基于相同 UTC 窗口、入库时间和指标口径比较两个发布版本。"
  def compare(finding, %Window{} = window, before_release, after_release) do
    if valid_release?(before_release) and valid_release?(after_release) and
         before_release != after_release and not DateTime.after?(window.until, DateTime.utc_now()) do
      [{:before, before_release}, {:after, after_release}]
      |> comparison(finding, window)
    else
      {:error, :invalid_finding_release_comparison}
    end
  end

  @doc "批量复查关闭分组，在相同口径下选择达到阈值的新发布版本。"
  def recurrences([], _detector, _window), do: %{}

  def recurrences(findings, detector, %Window{} = window) do
    retained_after = retained_after()
    releases = first_release_times(findings, retained_after, window.ingested_before)
    {kept, pending} = Enum.split_with(findings, &existing_recurrence?(&1, releases))
    baselines = historical_baselines(pending, detector, window, retained_after)

    groups =
      Enum.flat_map(pending, fn finding ->
        start_at = recurrence_start(finding, window, retained_after)

        if DateTime.before?(start_at, window.until) do
          [
            %{
              finding_id: finding.finding_id,
              tool: finding.component,
              start_at: start_at,
              failure_field: finding.metrics["failure_field"],
              error_code: finding.metrics["error_code"],
              disposition_release: finding.disposition_release
            }
          ]
        else
          []
        end
      end)

    measurements =
      groups
      |> recurrence_measurements(detector, window)
      |> Enum.group_by(& &1.finding_id)

    current = Map.new(kept, &{&1.finding_id, :keep})

    Enum.reduce(pending, current, fn finding, snapshots ->
      start_at = recurrence_start(finding, window, retained_after)
      baseline = baselines[finding.component]

      snapshot =
        measurements
        |> Map.get(finding.finding_id, [])
        |> Enum.reject(&preexisting?(finding, releases[&1.release]))
        |> Enum.filter(&threshold_met?(finding, &1, baseline))
        |> Enum.max_by(&{DateTime.to_unix(&1.last, :microsecond), &1.release}, fn -> nil end)
        |> snapshot(start_at, window, baseline)

      Map.put(snapshots, finding.finding_id, snapshot)
    end)
  end

  defp recurrence_measurements([], _detector, _window), do: []

  defp recurrence_measurements(groups, detector, window) do
    {eligible, match} = review_conditions(detector)

    call_query =
      Query.scoped(%{
        window_start: window.from,
        window_end: window.until,
        visible_until: window.ingested_before
      })

    fields = %{
      finding_id: dynamic([_call, group], group.finding_id),
      release: dynamic([call], call.mcp_release),
      total: dynamic(count()),
      occurrences: dynamic(filter(count(), ^match)),
      users: dynamic([call], filter(count(call.login, :distinct), ^match)),
      communities: dynamic([call], filter(count(call.community_slug, :distinct), ^match)),
      unknown_users: dynamic([call], filter(count(), is_nil(call.login) and ^match)),
      unknown_communities:
        dynamic([call], filter(count(), is_nil(call.community_slug) and ^match)),
      refs: dynamic([call], filter(fragment("array_agg(?::text)", call.call_id), ^match)),
      sample: dynamic([call], filter(fragment("min(?::text)", call.call_id), ^match)),
      last: dynamic([call], filter(max(call.occurred_at), ^match))
    }

    from(call in call_query,
      join: group in values(groups, @review_group_types),
      on: call.tool == group.tool and call.occurred_at >= group.start_at,
      where: ^eligible,
      where: not is_nil(call.mcp_release) and call.mcp_release != group.disposition_release,
      group_by: [group.finding_id, call.mcp_release],
      select: ^fields
    )
    |> Repo.all()
  end

  defp review_conditions("mcp_parameter_error") do
    {dynamic(true),
     dynamic(
       [call, group],
       fragment("? IS NOT DISTINCT FROM ?", call.failure_field, group.failure_field) and
         call.result == "rejected" and call.failure_stage == "parameter" and
         call.error_code == group.error_code
     )}
  end

  defp review_conditions("mcp_authorization_rate") do
    conditions(%{detector: "mcp_authorization_rate"})
  end

  defp first_release_times(findings, retained_after, visible_until) do
    latest_disposition = Enum.max_by(findings, &DateTime.to_unix(&1.disposition_at))
    finish = DateTime.add(latest_disposition.disposition_at, 1, :second)

    Query.scoped(%{
      window_start: retained_after,
      window_end: finish,
      visible_until: visible_until
    })
    |> where([call], not is_nil(call.mcp_release))
    |> group_by([call], call.mcp_release)
    |> select([call], {call.mcp_release, min(call.occurred_at)})
    |> Repo.all()
    |> Map.new()
  end

  defp historical_baselines([], _detector, _window, _retained_after), do: %{}

  defp historical_baselines(_findings, "mcp_parameter_error", _window, _retained_after), do: %{}

  defp historical_baselines(findings, "mcp_authorization_rate", window, retained_after) do
    previous = previous_window(window)

    if DateTime.before?(previous.from, retained_after) do
      %{}
    else
      tools = Enum.map(findings, & &1.component)
      McpQuery.authorization_groups(previous, tools)
    end
  end

  defp recurrence_start(finding, window, retained_after) do
    [window.from, DateTime.add(finding.disposition_at, 1, :second), retained_after]
    |> Enum.max_by(&DateTime.to_unix/1)
  end

  defp existing_recurrence?(finding, releases) do
    finding.recurrence_at != nil and finding.recurrence_snapshot != nil and
      retained?(finding.recurrence_at) and
      not preexisting?(finding, releases[finding.recurrence_release])
  end

  defp preexisting?(_finding, nil), do: false

  defp preexisting?(finding, first) do
    DateTime.before?(first, DateTime.add(finding.disposition_at, 1, :second))
  end

  @doc "返回待复核证据是否仍在原始调用明细的留存期。"
  def retained?(%DateTime{} = occurred_at) do
    not DateTime.before?(occurred_at, retained_after())
  end

  @doc "识别在人工处置前已存在、但可能刚入库的发布版本。"
  def preexisting_release?(finding, release, visible_until) do
    finding
    |> old_release_calls(visible_until)
    |> where([call], call.mcp_release == ^release)
    |> Repo.exists?()
  end

  defp comparison(labels, finding, window) do
    retained = retained?(window.from)

    groups =
      if retained do
        releases = Keyword.values(labels)

        finding
        |> subject(window)
        |> where([call], call.mcp_release in ^releases)
        |> measurements(finding)
        |> Map.new(&{&1.release, &1})
      else
        %{}
      end

    baseline = if retained, do: baseline(finding, window)

    sides =
      Map.new(labels, fn {side, release} ->
        {side, outcome(finding, release, groups[release], baseline, retained)}
      end)

    {:ok,
     Map.merge(sides, %{
       window_from: window.from,
       window_until: window.until,
       ingested_before: window.ingested_before
     })}
  end

  defp outcome(_, release, _, _, false) do
    %{
      release: release,
      sample_size: nil,
      occurrences: nil,
      ratio_ppm: nil,
      threshold_met: nil,
      evidence_status: "expired"
    }
  end

  defp outcome(finding, release, group, baseline, true) do
    group = group || %{total: 0, occurrences: 0}
    sufficient = sufficient?(finding, group, baseline)

    %{
      release: release,
      sample_size: group.total,
      occurrences: group.occurrences,
      ratio_ppm: if(group.total > 0, do: McpQuery.ratio(group.occurrences, group.total)),
      threshold_met: if(sufficient, do: threshold_met?(finding, group, baseline)),
      evidence_status: if(sufficient, do: "available", else: "insufficient")
    }
  end

  defp sufficient?(%{detector: "mcp_parameter_error"}, %{total: total}, _) do
    total >= McpParameterError.minimum_sample()
  end

  defp sufficient?(%{detector: "mcp_authorization_rate"}, %{total: total}, baseline) do
    minimum = McpAuthorizationRate.minimum_sample()
    total >= minimum and baseline != nil and baseline.total >= minimum
  end

  defp threshold_met?(%{detector: "mcp_parameter_error"}, group, _) do
    McpParameterError.threshold_met?(group.occurrences, group.total)
  end

  defp threshold_met?(%{detector: "mcp_authorization_rate"}, group, baseline) do
    baseline != nil and
      McpAuthorizationRate.threshold_met?(
        group.occurrences,
        group.total,
        baseline.occurrences,
        baseline.total
      )
  end

  defp subject(finding, window) do
    Query.scoped(%{
      tool: finding.component,
      window_start: window.from,
      window_end: window.until,
      visible_until: window.ingested_before
    })
  end

  defp measurements(query, finding) do
    {eligible, match} = conditions(finding)

    fields = %{
      release: dynamic([call], call.mcp_release),
      total: dynamic(count()),
      occurrences: dynamic(filter(count(), ^match)),
      last: dynamic([call], filter(max(call.occurred_at), ^match))
    }

    query
    |> where(^eligible)
    |> group_by([call], call.mcp_release)
    |> select(^fields)
    |> Repo.all()
  end

  defp conditions(%{detector: "mcp_parameter_error", metrics: metrics}) do
    field = metrics["failure_field"]
    code = metrics["error_code"]

    field_match =
      if is_nil(field) do
        dynamic([call], is_nil(call.failure_field))
      else
        dynamic([call], call.failure_field == ^field)
      end

    match =
      dynamic(
        [call],
        ^field_match and call.result == "rejected" and call.failure_stage == "parameter" and
          call.error_code == ^code
      )

    {dynamic(true), match}
  end

  defp conditions(%{detector: "mcp_authorization_rate"}) do
    eligible =
      dynamic(
        [call],
        call.result != "unknown" and
          (is_nil(call.failure_stage) or
             call.failure_stage in ["authorization", "quota", "execution"])
      )

    {eligible,
     dynamic([call], call.failure_stage == "authorization" and call.result == "rejected")}
  end

  defp baseline(%{detector: "mcp_parameter_error"}, _window), do: nil

  defp baseline(finding, window) do
    previous = previous_window(window)

    if retained?(previous.from) do
      {eligible, match} = conditions(finding)
      fields = %{total: dynamic(count()), occurrences: dynamic(filter(count(), ^match))}

      finding
      |> subject(previous)
      |> where(^eligible)
      |> select(^fields)
      |> Repo.one()
    end
  end

  defp previous_window(window) do
    duration = DateTime.diff(window.until, window.from, :second)
    %{window | from: DateTime.add(window.from, -duration, :second), until: window.from}
  end

  @doc "提供处置时已出现过的版本，包含之后才入库的调用。"
  def old_releases(finding, visible_until) do
    finding
    |> old_release_calls(visible_until)
    |> where([call], not is_nil(call.mcp_release))
    |> select([call], call.mcp_release)
  end

  defp old_release_calls(finding, visible_until) do
    Query.scoped(%{
      window_start: retained_after(),
      window_end: DateTime.add(finding.disposition_at, 1, :second),
      visible_until: visible_until
    })
  end

  defp snapshot(nil, _start_at, _window, _baseline), do: nil

  defp snapshot(group, start_at, window, baseline) do
    %{
      recurrence_at: DateTime.truncate(group.last, :second),
      recurrence_release: group.release,
      recurrence_from: start_at,
      recurrence_until: window.until,
      recurrence_ingested_before: window.ingested_before,
      recurrence_snapshot: %{
        "occurrences" => group.occurrences,
        "ratio_ppm" => McpQuery.ratio(group.occurrences, group.total),
        "evidence_completeness" => "complete",
        "evidence_refs" => group.refs,
        "metrics" =>
          %{
            "tool_calls" => group.total,
            "affected_users" => group.users,
            "affected_communities" => group.communities,
            "unknown_users" => group.unknown_users,
            "unknown_communities" => group.unknown_communities
          }
          |> Map.merge(baseline_metrics(baseline))
      }
    }
  end

  defp baseline_metrics(nil), do: %{}

  defp baseline_metrics(%{total: total, occurrences: occurrences}) do
    %{
      "baseline_calls" => total,
      "baseline_rejections" => occurrences,
      "baseline_ratio_ppm" => McpQuery.ratio(occurrences, total)
    }
  end

  defp retained_after, do: DateTime.add(DateTime.utc_now(:second), -@retention_days, :day)

  @doc "选择原始证据、补充历史证据或待人工复核的版本快照。"
  def evidence(%{source: "mcp", status: status} = finding, %{history: true} = options)
      when status in ["resolved", "ignored"] do
    if options[:review] in [nil, false] do
      {:ok, finding}
    else
      {:error, :invalid_finding_filter}
    end
  end

  def evidence(_, %{history: history}) when history not in [nil, false] do
    {:error, :invalid_finding_filter}
  end

  def evidence(finding, options) when is_map(options) do
    review_evidence(finding, options[:review])
  end

  defp review_evidence(finding, review) when review in [nil, false], do: {:ok, finding}

  defp review_evidence(%{status: status, recurrence_at: %DateTime{}} = finding, true)
       when status in ["resolved", "ignored"] do
    {:ok,
     %{
       finding
       | window_from: finding.recurrence_from,
         window_until: finding.recurrence_until,
         ingested_before: finding.recurrence_ingested_before,
         last_seen_at: finding.recurrence_at
     }}
  end

  defp review_evidence(_, true), do: {:error, :finding_recurrence_unverified}
  defp review_evidence(_, _), do: {:error, :invalid_finding_filter}
end
