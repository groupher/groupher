defmodule GroupherServer.Monitor.Findings.Attempt do
  @moduledoc """
  短事务登记执行身份；成功进度只在发布事务推进，失败独立回写。

      检测窗口 -> Attempt 短事务登记 -> 查询 -> 持锁发布或独立失败回写
  """
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Findings.{Persist, Window}
  alias Monitor.Findings.Model.DetectorState

  @default_budget_seconds 120
  def default_budget_seconds, do: @default_budget_seconds

  def begin(%Window{} = window, detector, version, budget \\ @default_budget_seconds) do
    Repo.transact_result(fn ->
      state = Persist.lock_state(window, detector, version)

      cond do
        version < state.detector_version or older_success?(state, window) ->
          {:ok, :stale}

        published?(state, window, version) ->
          {:ok, :stale}

        older_attempt?(state, window, version) ->
          {:ok, :stale}

        true ->
          now = DateTime.utc_now(:second)

          state
          |> Ecto.Changeset.change(
            attempt_id: Ecto.UUID.generate(),
            attempt_sequence: state.attempt_sequence + 1,
            attempt_status: "running",
            attempt_version: version,
            attempt_from: window.from,
            attempt_until: window.until,
            attempt_ingested_before: window.ingested_before,
            attempt_started_at: now,
            attempt_deadline: DateTime.add(now, budget),
            attempt_finished_at: nil,
            attempt_reason: nil
          )
          |> Repo.update()
      end
    end)
  end

  def valid?(state, attempt, window, version, now) do
    state.attempt_id == attempt.attempt_id and state.attempt_status == "running" and
      DateTime.before?(now, state.attempt_deadline) and state.attempt_version == version and
      state.attempt_from == window.from and state.attempt_until == window.until and
      state.attempt_ingested_before == window.ingested_before and
      version >= state.detector_version and
      not older_success?(state, window) and not published?(state, window, version)
  end

  @doc "发布最后一步以数据库当前时间核验期限；失败交由外层事务回滚。"
  def complete(state, attempt, window, version, fields) do
    query =
      from(s in DetectorState,
        where:
          s.id == ^state.id and s.attempt_id == ^attempt.attempt_id and
            s.attempt_status == "running" and s.attempt_version == ^version and
            s.attempt_from == ^window.from and s.attempt_until == ^window.until and
            s.attempt_ingested_before == ^window.ingested_before and
            s.attempt_deadline > fragment("clock_timestamp()")
      )

    case Repo.update_all(query, set: Map.to_list(fields)) do
      {1, _} -> {:ok, :completed}
      {0, _} -> {:error, :detector_attempt_expired}
    end
  end

  def fail(attempt, reason) do
    now = DateTime.utc_now(:second)

    query =
      from(s in DetectorState,
        where:
          s.id == ^attempt.id and s.attempt_id == ^attempt.attempt_id and
            s.attempt_status == "running",
        update: [
          set: [
            attempt_status:
              fragment(
                "CASE WHEN ? <= ? THEN 'expired' ELSE 'failed' END",
                s.attempt_deadline,
                ^now
              ),
            attempt_reason: ^reason,
            attempt_finished_at: ^now
          ]
        ]
      )

    {count, _} = Repo.update_all(query, [])

    if count == 0 do
      :telemetry.execute([:groupher, :monitor, :detector], %{count: 1}, %{
        result: :ignored_failure,
        reason: :superseded_attempt
      })
    end

    {:ok, :recorded}
  rescue
    _ ->
      :telemetry.execute([:groupher, :monitor, :detector], %{count: 1}, %{
        result: :failure,
        reason: :state_write_unavailable
      })

      {:error, :detector_state_unavailable}
  end

  defp older_success?(%{completed_until: nil}, _), do: false

  defp older_success?(state, window) do
    DateTime.after?(state.completed_until, window.until) or
      (state.completed_until == window.until and
         DateTime.after?(state.completed_ingested_before, window.ingested_before))
  end

  defp published?(%{completed_until: nil}, _, _), do: false

  defp published?(state, window, version) do
    state.detector_version >= version and
      (DateTime.after?(state.completed_until, window.until) or
         (state.completed_until == window.until and
            not DateTime.after?(window.ingested_before, state.completed_ingested_before)))
  end

  defp older_attempt?(%{attempt_until: nil}, _, _), do: false

  defp older_attempt?(state, window, version) do
    state.attempt_version > version or DateTime.after?(state.attempt_until, window.until) or
      (state.attempt_until == window.until and
         DateTime.after?(state.attempt_ingested_before, window.ingested_before))
  end
end
