defmodule GroupherServer.Monitor.Findings.Workflow do
  @moduledoc """
  编排检测发布和人工处置事务。

      当前窗口或处置请求 -> 锁定目标 -> Gate / Lifecycle -> 原子写入
  """

  alias GroupherServer.{Auth, Monitor, Repo}
  alias Auth.Actor
  alias Monitor.Gate
  alias Monitor.Findings.{Attempt, Lifecycle, Persist, Query, ReleaseReview, Window}

  @review_types %{
    recurrence_at: :utc_datetime,
    recurrence_release: :string,
    recurrence_from: :utc_datetime,
    recurrence_until: :utc_datetime,
    recurrence_ingested_before: :utc_datetime,
    recurrence_snapshot: :map
  }
  @cleared_review Map.new(Map.keys(@review_types), &{&1, nil})
  @doc "登记后发布；失败回写独立于发布事务。"
  def publish(window, detector, version, result) do
    case Attempt.begin(window, detector, version) do
      {:ok, :stale} -> {:ok, %{result: :stale, findings: 0}}
      {:ok, attempt} -> publish(window, detector, version, result, attempt)
      error -> error
    end
  end

  def publish(%Window{} = window, detector, version, result, attempt) do
    outcome =
      Repo.transact_result(fn ->
        state = Persist.lock_state(window, detector, version)
        now = DateTime.utc_now(:second)

        if Attempt.valid?(state, attempt, window, version, now) do
          identity = %{
            environment: window.environment,
            scope_key: window.scope_key,
            detector: detector
          }

          findings = Persist.groups(identity)
          {judgements, policy} = normalize(result)

          closed =
            findings
            |> Enum.filter(&(&1.status in ["resolved", "ignored"]))
            |> Enum.map(&review_baseline(&1, state, window, version))

          proposed =
            if result.validity != :unavailable and window.scope == :global and
                 detector in ["mcp_parameter_error", "mcp_authorization_rate"] do
              ReleaseReview.recurrences(closed, detector, window)
            else
              %{}
            end

          judgements =
            Enum.reduce(closed, judgements, fn finding, groups ->
              if is_map(proposed[finding.finding_id]) do
                original =
                  Enum.find(groups, &(Lifecycle.group_key(&1) == Lifecycle.group_key(finding))) ||
                    %{}

                judgement =
                  Map.merge(original, %{
                    source: finding.source,
                    component: finding.component,
                    reason: finding.reason,
                    outcome: :hit,
                    sample_count: proposed[finding.finding_id].recurrence_snapshot["occurrences"]
                  })

                [
                  judgement
                  | Enum.reject(
                      groups,
                      &(Lifecycle.group_key(&1) == Lifecycle.group_key(finding))
                    )
                ]
              else
                groups
              end
            end)

          same_window = state.baseline_until == window.until and state.baseline_version == version

          baseline =
            if same_window do
              state.group_baseline
            else
              Enum.reduce(findings, state.group_state, fn f, groups ->
                snapshot =
                  Map.take(
                    f,
                    ~w(detector_version occurrences ratio_ppm metrics evidence_refs evidence_metadata first_seen_at last_seen_at window_from window_until ingested_before last_confirmed_at history_until history_ingested_before)a ++
                      Map.keys(@review_types)
                  )
                  |> Jason.encode!()
                  |> Jason.decode!()

                Map.update(
                  groups,
                  Lifecycle.group_key(f),
                  %{
                    "active" => f.active,
                    "snapshot" => snapshot,
                    "status_version" => f.status_version
                  },
                  &Map.merge(&1, %{
                    "active" => f.active,
                    "snapshot" => snapshot,
                    "status_version" => f.status_version
                  })
                )
              end)
            end

          baseline =
            if state.baseline_version != version do
              Map.new(baseline, fn {key, group} ->
                {key, Map.drop(group, ["hits", "recoveries", "until"])}
              end)
            else
              baseline
            end

          baseline =
            Enum.reduce(judgements, baseline, fn group, acc ->
              Map.put_new(acc, Lifecycle.group_key(group), %{
                "active" => false,
                "hits" => 0,
                "recoveries" => 0
              })
            end)

          with {:ok, calculated} <- Lifecycle.advance(baseline, judgements, window, policy),
               {:ok, evaluated} <-
                 Lifecycle.notifications(calculated, state.group_state, window, version, policy),
               {:ok, :applied} <-
                 Persist.apply_groups(window, identity, version, evaluated, findings, now),
               {:ok, :reviewed} <- review(window, detector, evaluated, closed, proposed),
               {:ok, state} <- Persist.complete(state, window, version, now),
               {:ok, :completed} <-
                 Attempt.complete(state, attempt, window, version, %{
                   evaluation_status: Atom.to_string(result.validity),
                   sample_count: result.sample_count,
                   group_state: Map.new(evaluated, fn {key, value} -> {key, value.state} end),
                   group_baseline: baseline,
                   baseline_until: window.until,
                   baseline_version: version,
                   attempt_status: "succeeded",
                   attempt_finished_at: DateTime.utc_now(:second),
                   attempt_reason: nil
                 }) do
            {:ok,
             %{
               result: :applied,
               findings:
                 Enum.count(evaluated, fn {_, v} ->
                   v.state["active"] and v.judgement.outcome == :hit and
                     not is_nil(v.judgement[:candidate])
                 end)
             }}
          end
        else
          if state.attempt_id == attempt.attempt_id and state.attempt_status == "running" and
               not DateTime.before?(now, state.attempt_deadline) do
            {:error, :detector_attempt_expired}
          else
            {:ok, %{result: :stale, findings: 0}}
          end
        end
      end)

    if match?({:error, _}, outcome), do: Attempt.fail(attempt, "publish_failed")
    outcome
  rescue
    _ ->
      Attempt.fail(attempt, "publish_failed")
      {:error, :finding_write_unavailable}
  end

  defp normalize(%{
         groups: groups,
         policy: policy,
         validity: validity,
         sample_count: sample_count
       })
       when is_list(groups) and validity in [:valid, :insufficient, :unavailable] and
              is_integer(sample_count) and sample_count >= 0 and
              (validity != :valid or sample_count > 0) do
    groups =
      if validity == :unavailable do
        Enum.map(groups, &Map.merge(&1, %{outcome: :unavailable, candidate: nil}))
      else
        groups
      end

    {groups, policy}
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

  defp review_baseline(finding, state, window, version) do
    baseline = state.group_baseline[Lifecycle.group_key(finding)] || %{}

    if state.baseline_until == window.until and state.baseline_version == version and
         baseline["status_version"] == finding.status_version and is_map(baseline["snapshot"]) do
      Enum.reduce(@review_types, finding, fn {field, type}, acc ->
        value = baseline["snapshot"][Atom.to_string(field)]

        value =
          if type == :utc_datetime and is_binary(value) do
            DateTime.from_iso8601(value) |> elem(1)
          else
            value
          end

        Map.put(acc, field, value)
      end)
    else
      finding
    end
  end

  defp review(%{scope: :global} = window, detector, evaluated, findings, proposed)
       when detector in ["mcp_parameter_error", "mcp_authorization_rate"] do
    updates =
      Enum.map(findings, fn finding ->
        decision = evaluated[Lifecycle.group_key(finding)]

        if decision && decision.judgement.outcome in [:hit, :recovered] do
          review_update(finding, proposed[finding.finding_id], window, decision.state["active"])
        else
          nil
        end
      end)

    Persist.reviews(Enum.reject(updates, &is_nil/1))
  end

  defp review(_, _, _, _, _), do: {:ok, :reviewed}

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
