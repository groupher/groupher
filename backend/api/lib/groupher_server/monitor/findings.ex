defmodule GroupherServer.Monitor.Findings do
  @moduledoc """
  使用可复现的检测窗口发布发现，并对已授权范围提供读取。

      Worker detection -> transactional Findings -> authorized list and evidence
  """

  alias __MODULE__.{
    CommandPending,
    Cursor,
    McpAuthorizationRate,
    McpParameterError,
    Presentation,
    Query,
    ReleaseReview,
    TicketProjectionFailure,
    Window,
    Workflow
  }

  alias GroupherServer.Monitor
  alias Monitor.Gate

  @doc "完成一次检测后原子发布。失败不修改上次成功结果。"
  def scan(scope, selection, options) when is_map(options) do
    with {:ok, window} <- Window.new(scope, options),
         {:ok, detector} <- detector(selection),
         {:ok, attempt} <-
           Monitor.Findings.Attempt.begin(
             window,
             detector.key(),
             detector.version(),
             options[:attempt_budget_seconds] || Monitor.Findings.Attempt.default_budget_seconds()
           ) do
      if attempt == :stale do
        {:ok, %{result: :stale, findings: 0}}
      else
        detect_and_publish(detector, window, options, attempt)
      end
    end
  end

  defp detect_and_publish(detector, window, options, attempt) do
    case detector.detect(window, options) do
      {:ok, result} ->
        Workflow.publish(window, detector.key(), detector.version(), result, attempt)

      {:error, reason} = error ->
        Monitor.Findings.Attempt.fail(attempt, attempt_failure_reason(reason))
        error
    end
  rescue
    _ ->
      Monitor.Findings.Attempt.fail(attempt, "query_failed")
      {:error, :detector_query_unavailable}
  end

  defp attempt_failure_reason(:api_collection_unavailable), do: "collection_unavailable"
  defp attempt_failure_reason(:api_sample_coverage_incomplete), do: "sample_coverage_incomplete"
  defp attempt_failure_reason(_), do: "query_failed"

  @doc "查询已授权范围的发现列表。"
  defdelegate list(scope, options), to: Query

  @doc "查询已授权范围的发现详情。"
  def detail(scope, id) do
    with {:ok, finding} <- Query.detail(scope, id) do
      {:ok, public_fields(finding)}
    end
  end

  @doc "批量读取相同范围的公开发现字段，用于校验公开来源引用。"
  def details(scope, ids) do
    with {:ok, findings} <- Query.details(scope, ids) do
      {:ok, Enum.map(findings, &public_fields/1)}
    end
  end

  @doc "在已授权的平台范围内记录一次人工处置。"
  def decide(scope, id, actor, action, options) do
    with {:ok, finding} <- Workflow.decide(scope, id, actor, action, options) do
      {:ok, public_fields(finding)}
    end
  end

  @doc "在同一授权、工具和 UTC 窗口下对照两个 MCP 发布版本。"
  def compare_releases(:global, id, before_release, after_release, options)
      when is_map(options) do
    with {:ok, finding} <- Query.detail(:global, id),
         {:ok, :pass} <- match_source(finding, "mcp"),
         {:ok, window} <- Window.new(:global, comparison_options(finding, options)) do
      ReleaseReview.compare(finding, window, before_release, after_release)
    end
  end

  def compare_releases(_, _, _, _, _), do: {:error, :invalid_finding_release_comparison}

  defp comparison_options(finding, options) do
    until = options[:until] || finding.window_until

    %{
      from: options[:from] || finding.window_from,
      until: until,
      ingested_before: options[:ingested_before] || options[:until] || finding.ingested_before
    }
  end

  @doc "在字段授权范围中读取发现、详情或对应证据。"
  def visible(:list, scope, source, actor, facts, options) do
    Query.visible_list(scope, source, actor, facts, options)
  end

  def visible(:detail, scope, source, actor, facts, %{finding_id: id}) do
    with {:ok, finding} <- Query.visible_detail(scope, source, actor, facts, id) do
      {:ok, public_fields(finding)}
    end
  end

  def visible(:evidence, scope, source, actor, facts, %{finding_id: id} = options) do
    with {:ok, :pass} <- evidence_access(scope, source, actor, facts, options),
         {:ok, finding} <- Query.visible_detail(scope, source, actor, facts, id) do
      evidence_from(scope, finding, options)
    end
  end

  defp evidence_access(scope, source, actor, facts, options) when source in ["logs", "mcp"] do
    Gate.logs_user_access(actor, scope, facts, options[:login])
  end

  defp evidence_access(_scope, _source, _actor, _facts, _options), do: {:ok, :pass}

  @doc "读取与原检测窗口、分组和已授权范围一致的证据。"
  def evidence(scope, id, options) do
    with {:ok, finding} <- Query.detail(scope, id),
         {:ok, :pass} <- match_source(finding, options[:source]) do
      evidence_from(scope, finding, options)
    end
  end

  defp evidence_from(scope, finding, options) do
    with {:ok, :pass} <- check_snapshot(finding, options),
         {:ok, snapshot} <- ReleaseReview.evidence(finding, options),
         {:ok, detector} <- detector(finding.detector) do
      detector.evidence(scope, snapshot, options)
    end
  end

  defp check_snapshot(finding, %{snapshot_token: token}) do
    if Cursor.snapshot_token(finding) == token do
      {:ok, :pass}
    else
      {:error, :finding_snapshot_stale}
    end
  end

  defp check_snapshot(_, _), do: {:ok, :pass}

  defp public_fields(finding) do
    finding
    |> Map.from_struct()
    |> Presentation.describe()
    |> Map.put(:snapshot_token, Cursor.snapshot_token(finding))
    |> Map.drop([
      :__meta__,
      :environment,
      :scope_key,
      :community_id,
      :evidence_refs,
      :evidence_metadata,
      :recurrence_snapshot,
      :history_until,
      :history_ingested_before
    ])
  end

  defp match_source(_finding, nil), do: {:ok, :pass}
  defp match_source(%{source: source}, source), do: {:ok, :pass}
  defp match_source(_, _), do: {:error, :finding_not_found}

  @doc "按社区 ID 分页调度待检测的社区。"
  defdelegate community_page(after_id, limit, now), to: Query

  defp detector("command_pending"), do: {:ok, CommandPending}
  defp detector(:command_pending), do: {:ok, CommandPending}
  defp detector("ticket_projection_failure"), do: {:ok, TicketProjectionFailure}
  defp detector(:ticket_projection_failure), do: {:ok, TicketProjectionFailure}
  defp detector("mcp_parameter_error"), do: {:ok, McpParameterError}
  defp detector(:mcp_parameter_error), do: {:ok, McpParameterError}
  defp detector("mcp_authorization_rate"), do: {:ok, McpAuthorizationRate}
  defp detector(:mcp_authorization_rate), do: {:ok, McpAuthorizationRate}
  defp detector("api_server_error_rate"), do: {:ok, Monitor.Findings.ApiServerErrorRate}
  defp detector(:api_server_error_rate), do: {:ok, Monitor.Findings.ApiServerErrorRate}
  defp detector("api_execution_failure_rate"), do: {:ok, Monitor.Findings.ApiExecutionFailureRate}
  defp detector(:api_execution_failure_rate), do: {:ok, Monitor.Findings.ApiExecutionFailureRate}
  defp detector("api_authorization_rate"), do: {:ok, Monitor.Findings.ApiAuthorizationRate}
  defp detector(:api_authorization_rate), do: {:ok, Monitor.Findings.ApiAuthorizationRate}
  defp detector("api_slow_request"), do: {:ok, Monitor.Findings.ApiSlowRequest}
  defp detector(:api_slow_request), do: {:ok, Monitor.Findings.ApiSlowRequest}
  defp detector(_), do: {:error, :finding_detector_unavailable}
end
