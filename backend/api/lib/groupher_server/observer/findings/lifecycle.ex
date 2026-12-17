defmodule GroupherServer.Observer.Findings.Lifecycle do
  @moduledoc """
  管理人工处置的状态版本与复发规则。

      当前发现与预期版本 -> 合法状态 -> 更新快照
  """

  alias GroupherServer.Observer
  alias Observer.Findings.ReleaseReview

  @review_types %{
    recurrence_at: :utc_datetime,
    recurrence_release: :string,
    recurrence_from: :utc_datetime,
    recurrence_until: :utc_datetime,
    recurrence_ingested_before: :utc_datetime,
    recurrence_snapshot: :map
  }
  @cleared_review Map.new(Map.keys(@review_types), &{&1, nil})
  @doc "校验预期版本、处置和复发条件。"
  def transition(%{status_version: version}, _, _, expected) when version != expected do
    {:error, :finding_disposition_conflict}
  end

  def transition(%{status: "open"}, :resolve, _, _), do: {:ok, "resolved"}
  def transition(%{status: "open"}, :ignore, _, _), do: {:ok, "ignored"}

  def transition(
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

  def transition(_, :reopen, _, _), do: {:error, :finding_recurrence_unverified}
  def transition(_, _, _, _), do: {:error, :invalid_finding_decision}

  @doc "在人工处置时保留或提升相应的证据快照。"
  def disposition_fields(finding, "open") do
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

  def disposition_fields(finding, _closed) do
    Map.merge(@cleared_review, %{
      history_until: finding.window_until,
      history_ingested_before: finding.ingested_before
    })
  end
end
