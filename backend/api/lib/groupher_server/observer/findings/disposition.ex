defmodule GroupherServer.Observer.Findings.Disposition do
  @moduledoc """
  在同一事务内写入发现的当前处置状态和历史，避免覆盖他人的决定。

      已授权管理操作 -> 锁定发现 -> 校验版本与证据 -> 原子提交处置
  """
  import Ecto.Query

  alias GroupherServer.Observer.Findings.{Query, ReleaseReview}
  alias GroupherServer.Observer.Findings.Model.{Disposition, Finding}
  alias GroupherServer.Repo

  @review_types %{
    recurrence_at: :utc_datetime,
    recurrence_release: :string,
    recurrence_from: :utc_datetime,
    recurrence_until: :utc_datetime,
    recurrence_ingested_before: :utc_datetime,
    recurrence_snapshot: :map
  }
  @cleared_review Map.new(Map.keys(@review_types), &{&1, nil})
  @update_types Map.merge(@review_types, %{
                  finding_id: Ecto.UUID,
                  active: :boolean,
                  history_until: :utc_datetime,
                  history_ingested_before: :utc_datetime
                })
  @snapshot_fields ~w(detector_version occurrences ratio_ppm metrics evidence_refs evidence_metadata first_seen_at last_seen_at window_from window_until ingested_before)a

  @doc "按客户端读到的状态版本执行解决、忽略或人工重开。"
  def decide(:global, id, actor_id, action, %{release: release, expected_version: version})
      when is_integer(actor_id) and actor_id > 0 and is_integer(version) and version >= 0 do
    if ReleaseReview.valid_release?(release) do
      Repo.transact_result(fn ->
        with {:ok, finding} <- Query.locked_mcp(id),
             {:ok, status} <- transition(finding, action, release, version) do
          persist(finding, actor_id, status, release)
        end
      end)
    else
      {:error, :invalid_finding_decision}
    end
  end

  def decide(:global, _, _, _, _), do: {:error, :invalid_finding_decision}
  def decide(_, _, _, _, _), do: {:error, :invalid_finding_scope}

  @doc "发布成功后刷新各关闭分组的待复核快照，人工状态保持独立。"
  def review(%{scope: :global} = window, detector, candidates)
      when detector in ["mcp_parameter_error", "mcp_authorization_rate"] do
    findings =
      from(f in Finding,
        where: f.environment == ^window.environment and f.scope_key == ^window.scope_key,
        where: f.detector == ^detector and f.source == "mcp" and f.status != "open",
        order_by: f.finding_id,
        lock: "FOR UPDATE"
      )
      |> Repo.all()

    proposed = ReleaseReview.recurrences(findings, detector, window)
    active_groups = MapSet.new(candidates, &{&1.component, &1.reason})

    updates =
      Enum.map(findings, fn finding ->
        active = MapSet.member?(active_groups, {finding.component, finding.reason})
        review_update(finding, proposed[finding.finding_id], window, active)
      end)

    persist_reviews(updates)
  end

  def review(_, _, _), do: {:ok, :reviewed}

  @doc "选择原始证据、补充历史证据或待人工复核的版本快照。"
  def evidence(%{source: "mcp", status: status} = finding, %{history: true} = options)
      when status in ["resolved", "ignored"] do
    if options[:review] in [nil, false],
      do: {:ok, finding},
      else: {:error, :invalid_finding_filter}
  end

  def evidence(_, %{history: history}) when history not in [nil, false],
    do: {:error, :invalid_finding_filter}

  def evidence(finding, options) when is_map(options),
    do: review_evidence(finding, options[:review])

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

  defp transition(%{status_version: version}, _, _, expected) when version != expected do
    {:error, :finding_disposition_conflict}
  end

  defp transition(%{status: "open"}, :resolve, _, _), do: {:ok, "resolved"}
  defp transition(%{status: "open"}, :ignore, _, _), do: {:ok, "ignored"}

  defp transition(
         %{status: status, recurrence_release: release, recurrence_at: %DateTime{} = at} = finding,
         :reopen,
         release,
         _
       )
       when status in ["resolved", "ignored"] do
    if finding.recurrence_snapshot != nil and ReleaseReview.retained?(at) and
         not ReleaseReview.preexisting_release?(finding, release, DateTime.utc_now()) do
      {:ok, "open"}
    else
      {:error, :finding_recurrence_unverified}
    end
  end

  defp transition(_, :reopen, _, _), do: {:error, :finding_recurrence_unverified}
  defp transition(_, _, _, _), do: {:error, :invalid_finding_decision}

  defp persist(finding, actor_id, status, release) do
    now = DateTime.utc_now(:second)
    version = finding.status_version + 1

    changes =
      disposition_fields(finding, status)
      |> Map.merge(%{
        status: status,
        status_version: version,
        disposition_release: release,
        disposition_at: now
      })

    with {:ok, updated} <- finding |> Ecto.Changeset.change(changes) |> Repo.update(),
         {:ok, _history} <-
           Repo.insert(%Disposition{
             finding_id: finding.finding_id,
             status: status,
             status_version: version,
             actor_id: actor_id,
             release: release,
             occurred_at: now,
             evidence_snapshot: Map.take(updated, @snapshot_fields)
           }) do
      {:ok, updated}
    end
  end

  defp disposition_fields(finding, "open") do
    snapshot = finding.recurrence_snapshot

    @cleared_review
    |> Map.merge(%{
      active: true,
      occurrences: snapshot["occurrences"],
      ratio_ppm: snapshot["ratio_ppm"],
      metrics: Map.merge(finding.metrics, snapshot["metrics"]),
      evidence_refs: snapshot["evidence_refs"],
      evidence_metadata: %{"mcp_release" => finding.recurrence_release},
      last_seen_at: finding.recurrence_at,
      window_from: finding.recurrence_from,
      window_until: finding.recurrence_until,
      ingested_before: finding.recurrence_ingested_before,
      history_until: nil,
      history_ingested_before: nil
    })
  end

  defp disposition_fields(finding, _closed) do
    Map.merge(@cleared_review, %{
      history_until: finding.window_until,
      history_ingested_before: finding.ingested_before
    })
  end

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

  defp persist_reviews([]), do: {:ok, :reviewed}

  defp persist_reviews(updates) do
    from(f in Finding,
      join: update in values(updates, @update_types),
      on: f.finding_id == update.finding_id,
      update: [
        set: [
          active: update.active,
          recurrence_at: update.recurrence_at,
          recurrence_release: update.recurrence_release,
          recurrence_from: update.recurrence_from,
          recurrence_until: update.recurrence_until,
          recurrence_ingested_before: update.recurrence_ingested_before,
          recurrence_snapshot: update.recurrence_snapshot,
          history_until: update.history_until,
          history_ingested_before: update.history_ingested_before
        ]
      ]
    )
    |> Repo.update_all([])

    {:ok, :reviewed}
  end
end
