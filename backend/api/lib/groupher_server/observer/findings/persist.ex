defmodule GroupherServer.Observer.Findings.Persist do
  @moduledoc """
  写入检测窗口、发现和处置历史。调用方拥有事务。

      Workflow -> Persist -> 检测状态、发现及处置历史
  """

  import Ecto.Query

  alias GroupherServer.{Observer, Repo}
  alias Observer.Findings.Lifecycle
  alias Observer.Findings.Model.{DetectorState, Disposition, Finding}

  @state_identity [:environment, :scope_key, :detector]
  @group_identity [:environment, :scope_key, :detector, :source, :component, :reason]

  @review_types %{
    recurrence_at: :utc_datetime,
    recurrence_release: :string,
    recurrence_from: :utc_datetime,
    recurrence_until: :utc_datetime,
    recurrence_ingested_before: :utc_datetime,
    recurrence_snapshot: :map
  }
  @update_types Map.merge(@review_types, %{
                  finding_id: Ecto.UUID,
                  active: :boolean,
                  history_until: :utc_datetime,
                  history_ingested_before: :utc_datetime
                })
  @snapshot_fields ~w(detector_version occurrences ratio_ppm metrics evidence_refs evidence_metadata first_seen_at last_seen_at window_from window_until ingested_before)a

  @doc "记录本次窗口成功完成的边界。"
  def complete(state, window, version, now) do
    state
    |> Ecto.Changeset.change(
      completed_until: window.until,
      completed_ingested_before: window.ingested_before,
      succeeded_at: now,
      detector_version: version
    )
    |> Repo.update()
  end

  @doc "先消退同一检测器的开放发现，由本轮候选重新激活。"
  def deactivate_open(identity, now) do
    from(f in Finding,
      where: f.environment == ^identity.environment and f.scope_key == ^identity.scope_key,
      where: f.detector == ^identity.detector and f.active and f.status == "open"
    )
    |> Repo.update_all(set: [active: false, computed_at: now])
  end

  @doc "确保同一范围同一检测器的写入串行执行。"
  def lock_state(window, detector, version) do
    Repo.insert_all(
      DetectorState,
      [
        %{
          environment: window.environment,
          scope_key: window.scope_key,
          detector: detector,
          detector_version: version,
          community_id: window.community_id
        }
      ],
      on_conflict: :nothing,
      conflict_target: @state_identity
    )

    Repo.one!(
      from(s in DetectorState,
        where:
          s.environment == ^window.environment and s.scope_key == ^window.scope_key and
            s.detector == ^detector,
        lock: "FOR UPDATE"
      )
    )
  end

  @doc "按分组身份保存新候选及开放发现的当前检测结果。"
  def upsert_findings(_window, _identity, _version, [], _now), do: {:ok, :upserted}

  def upsert_findings(window, identity, version, candidates, now) do
    entries =
      Enum.map(candidates, fn candidate ->
        candidate
        |> Map.put_new(:ratio_ppm, 0)
        |> Map.put_new(:evidence_metadata, %{})
        |> Map.merge(identity)
        |> Map.merge(%{
          finding_id: Ecto.UUID.generate(),
          community_id: window.community_id,
          detector_version: version,
          active: true,
          computed_at: now,
          created_at: now,
          window_from: window.from,
          window_until: window.until,
          ingested_before: window.ingested_before
        })
      end)

    update =
      from(f in Finding,
        where: f.status == "open",
        update: [
          set: [
            active: true,
            detector_version: fragment("EXCLUDED.detector_version"),
            title: fragment("EXCLUDED.title"),
            occurrences: fragment("EXCLUDED.occurrences"),
            ratio_ppm: fragment("EXCLUDED.ratio_ppm"),
            metrics: fragment("EXCLUDED.metrics"),
            evidence_refs: fragment("EXCLUDED.evidence_refs"),
            evidence_metadata: fragment("EXCLUDED.evidence_metadata"),
            first_seen_at: fragment("least(?, EXCLUDED.first_seen_at)", f.first_seen_at),
            last_seen_at: fragment("EXCLUDED.last_seen_at"),
            computed_at: fragment("EXCLUDED.computed_at"),
            window_from: fragment("EXCLUDED.window_from"),
            window_until: fragment("EXCLUDED.window_until"),
            ingested_before: fragment("EXCLUDED.ingested_before")
          ]
        ]
      )

    Repo.insert_all(Finding, entries, conflict_target: @group_identity, on_conflict: update)

    {:ok, :upserted}
  end

  @doc "保存新的人工状态和与之对应的历史记录。"
  def disposition(finding, actor_id, status, release) do
    now = DateTime.utc_now(:second)
    version = finding.status_version + 1

    changes =
      Lifecycle.disposition_fields(finding, status)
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

  @doc "批量刷新已关闭发现的复查快照。"
  def reviews([]), do: {:ok, :reviewed}

  def reviews(updates) do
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
