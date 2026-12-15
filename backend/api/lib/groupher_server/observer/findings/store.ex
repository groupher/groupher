defmodule GroupherServer.Observer.Findings.Store do
  @moduledoc """
  将检测器状态、消退与发现快照写入同一事务。数据库行锁串行化同一检测范围。

      Detector candidates -> lock detector state -> commit Findings and window
  """

  import Ecto.Query

  alias GroupherServer.{Observer, Repo}
  alias Observer.Findings.Model.{DetectorState, Finding}
  alias Observer.Findings.{Disposition, Window}

  @state_identity [:environment, :scope_key, :detector]
  @group_identity [:environment, :scope_key, :detector, :source, :component, :reason]

  @doc "只提交当前版本尚未成功计算的窗口。"
  def publish(%Window{} = window, detector, version, candidates) do
    now = DateTime.utc_now(:second)

    Repo.transact_result(fn ->
      state = lock_state(window, detector, version)

      if current_window?(state, window, version) do
        identity = %{
          environment: window.environment,
          scope_key: window.scope_key,
          detector: detector
        }

        from(f in Finding,
          where: f.environment == ^identity.environment and f.scope_key == ^identity.scope_key,
          where: f.detector == ^detector and f.active and f.status == "open"
        )
        |> Repo.update_all(set: [active: false, computed_at: now])

        with {:ok, :upserted} <- upsert_findings(window, identity, version, candidates, now),
             {:ok, :reviewed} <- Disposition.review(window, detector, candidates),
             {:ok, _updated} <-
               state
               |> Ecto.Changeset.change(
                 completed_until: window.until,
                 completed_ingested_before: window.ingested_before,
                 succeeded_at: now,
                 detector_version: version
               )
               |> Repo.update() do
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

  defp lock_state(window, detector, version) do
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

  defp upsert_findings(_window, _identity, _version, [], _now), do: {:ok, :upserted}

  defp upsert_findings(window, identity, version, candidates, now) do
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
end
