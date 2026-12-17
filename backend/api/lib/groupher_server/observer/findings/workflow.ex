defmodule GroupherServer.Observer.Findings.Workflow do
  @moduledoc """
  编排检测发布和人工处置事务。

      当前窗口或处置请求 -> 锁定目标 -> Gate / Lifecycle -> 原子写入
  """

  alias GroupherServer.{Auth, Observer, Repo}
  alias Auth.Actor
  alias Observer.Gate
  alias Observer.Findings.{Lifecycle, Persist, Query, ReleaseReview, Window}

  @review_types %{
    recurrence_at: :utc_datetime,
    recurrence_release: :string,
    recurrence_from: :utc_datetime,
    recurrence_until: :utc_datetime,
    recurrence_ingested_before: :utc_datetime,
    recurrence_snapshot: :map
  }
  @cleared_review Map.new(Map.keys(@review_types), &{&1, nil})
  @doc "只提交当前版本尚未成功计算的窗口。"
  def publish(%Window{} = window, detector, version, candidates) do
    now = DateTime.utc_now(:second)

    Repo.transact_result(fn ->
      state = Persist.lock_state(window, detector, version)

      if current_window?(state, window, version) do
        identity = %{
          environment: window.environment,
          scope_key: window.scope_key,
          detector: detector
        }

        Persist.deactivate_open(identity, now)

        with {:ok, :upserted} <-
               Persist.upsert_findings(window, identity, version, candidates, now),
             {:ok, :reviewed} <- review(window, detector, candidates),
             {:ok, _updated} <- Persist.complete(state, window, version, now) do
          {:ok, %{result: :applied, findings: length(candidates)}}
        end
      else
        {:ok, %{result: :stale, findings: 0}}
      end
    end)
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error] ->
      {:error, :finding_write_unavailable}
  end

  @doc "在持锁事务内授权并按客户端版本执行人工处置。"
  def decide(:global, id, actor, action, %{release: release, expected_version: version})
      when is_integer(version) and version >= 0 do
    with true <- ReleaseReview.valid_release?(release) do
      Repo.transact_result(fn ->
        with {:ok, facts} <- Gate.management_facts(actor),
             {:ok, finding} <- Query.locked_mcp(id),
             {:ok, :pass} <- Gate.access_check(actor, finding, facts),
             {:ok, status} <- Lifecycle.transition(finding, action, release, version) do
          %Actor{user: %{id: actor_id}} = actor
          Persist.disposition(finding, actor_id, status, release)
        end
      end)
    else
      _ -> {:error, :invalid_finding_decision}
    end
  end

  def decide(:global, _, _, _, _), do: {:error, :invalid_finding_decision}
  def decide(_, _, _, _, _), do: {:error, :invalid_finding_scope}

  defp current_window?(state, window, version) do
    state.detector_version <= version and later_window?(state, window)
  end

  defp later_window?(%{completed_until: nil}, _window), do: true

  defp later_window?(state, window) do
    case DateTime.compare(window.until, state.completed_until) do
      :gt ->
        true

      :lt ->
        false

      :eq ->
        DateTime.after?(
          window.ingested_before,
          state.completed_ingested_before || state.completed_until
        )
    end
  end

  defp review(%{scope: :global} = window, detector, candidates)
       when detector in ["mcp_parameter_error", "mcp_authorization_rate"] do
    findings = Query.locked_closed_mcp(window, detector)
    proposed = ReleaseReview.recurrences(findings, detector, window)
    active_groups = MapSet.new(candidates, &{&1.component, &1.reason})

    updates =
      Enum.map(findings, fn finding ->
        active = MapSet.member?(active_groups, {finding.component, finding.reason})
        review_update(finding, proposed[finding.finding_id], window, active)
      end)

    Persist.reviews(updates)
  end

  defp review(_, _, _), do: {:ok, :reviewed}

  defp review_update(finding, proposed, window, active) do
    review =
      case proposed do
        :keep -> Map.take(finding, Map.keys(@review_types))
        nil -> @cleared_review
        snapshot -> snapshot
      end

    Map.merge(review, %{
      finding_id: finding.finding_id,
      active: active,
      history_until: window.until,
      history_ingested_before: window.ingested_before
    })
  end
end
