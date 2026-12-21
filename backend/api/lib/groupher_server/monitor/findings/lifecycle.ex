defmodule GroupherServer.Monitor.Findings.Lifecycle do
  @moduledoc """
  管理人工处置的状态版本与复发规则。

      当前发现与预期版本 -> 合法状态 -> 更新快照
  """

  alias GroupherServer.Monitor
  alias Monitor.Findings.ReleaseReview

  @review_types %{
    recurrence_at: :utc_datetime,
    recurrence_release: :string,
    recurrence_from: :utc_datetime,
    recurrence_until: :utc_datetime,
    recurrence_ingested_before: :utc_datetime,
    recurrence_snapshot: :map
  }
  @cleared_review Map.new(Map.keys(@review_types), &{&1, nil})
  @doc "从进入窗口前的完整组集合重算修订，每个窗口只贡献一次。"
  def advance(previous, judgements, window, policy) do
    proposed = Map.new(judgements, fn group -> {group_key(group), group} end)
    keys = Enum.uniq(Map.keys(previous) ++ Map.keys(proposed))

    result =
      Map.new(keys, fn key ->
        before = Map.get(previous, key, %{"active" => false, "hits" => 0, "recoveries" => 0})
        group = Map.get(proposed, key, %{outcome: :insufficient, sample_count: 0})

        adjacent =
          before["until"] == DateTime.to_iso8601(DateTime.add(window.until, -policy.step_seconds))

        hits = if adjacent, do: before["hits"] || 0, else: 0
        recoveries = if adjacent, do: before["recoveries"] || 0, else: 0

        {hits, recoveries} =
          case group.outcome do
            :hit -> {hits + 1, 0}
            :recovered -> {0, recoveries + 1}
            _ -> {0, 0}
          end

        active =
          cond do
            group.outcome == :hit and hits >= policy.trigger_windows -> true
            group.outcome == :recovered and recoveries >= policy.recovery_windows -> false
            true -> before["active"] || false
          end

        state =
          before
          |> Map.merge(%{
            "active" => active,
            "hits" => hits,
            "recoveries" => recoveries,
            "until" => DateTime.to_iso8601(window.until),
            "outcome" => Atom.to_string(group.outcome),
            "sample_count" => group.sample_count
          })

        {key, %{state: state, judgement: group}}
      end)

    {:ok, result}
  end

  @doc "冷却使用独立通知身份，同窗修订既不重复消费也不延长期限。"
  def notifications(evaluated, current, window, version, policy) do
    target = DateTime.to_iso8601(window.until)

    result =
      Map.new(evaluated, fn {key, value} ->
        previous = current[key] || %{}
        same = previous["notified_window"] == target and previous["notified_version"] == version
        cooldown = if previous["notified_version"] == version, do: previous["cooldown_until"]

        eligible =
          value.judgement.outcome == :hit and value.state["active"] and
            value.state["hits"] >= policy.trigger_windows

        due = eligible and not same and (is_nil(cooldown) or target >= cooldown)

        state =
          cond do
            same ->
              Map.merge(
                value.state,
                Map.take(previous, ["notified_window", "notified_version", "cooldown_until"])
              )

            due ->
              Map.merge(value.state, %{
                "notified_window" => target,
                "notified_version" => version,
                "cooldown_until" =>
                  DateTime.to_iso8601(DateTime.add(window.until, policy.cooldown_seconds))
              })

            true ->
              value.state
          end

        {key, %{value | state: Map.put(state, "notification_due", due)}}
      end)

    {:ok, result}
  end

  def group_key(group) do
    Enum.join([group.source, group.component, group.reason], "\u001f")
  end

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
      evidence_metadata: %{
        "mcp_release" => finding.recurrence_release,
        "evidence_completeness" => snapshot["evidence_completeness"]
      },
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
