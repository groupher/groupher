defmodule GroupherServer.Monitor.Findings.Runs do
  @moduledoc """
  读取已授权来源的检测执行状态；执行成功、样本资格与问题活跃性分别表达。

      操作者及授权范围 -> Gate -> DetectorState -> Attempt 与成功窗口 DTO
  """
  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Findings.{Window, Model.DetectorState}
  alias Monitor.Gate

  @detectors %{
    "logs" => ["command_pending", "ticket_projection_failure"],
    "mcp" => ["mcp_parameter_error", "mcp_authorization_rate"],
    "api" => [
      "api_server_error_rate",
      "api_execution_failure_rate",
      "api_authorization_rate",
      "api_slow_request"
    ]
  }

  def read(range, source, access), do: read_at(range, source, access, DateTime.utc_now(:second))

  @doc "在指定 UTC 时刻读取授权范围内的执行状态。"
  def read_at(range, source, {actor, facts}, %DateTime{} = now) do
    with {:ok, :pass} <- Gate.read_access(actor, range, source, facts),
         {:ok, identity} <- Window.identity(range),
         {:ok, keys} <- detectors(source) do
      rows =
        Repo.all(
          from(s in DetectorState,
            where:
              s.environment == ^identity.environment and s.scope_key == ^identity.scope_key and
                s.detector in ^keys
          )
        )

      by_key = Map.new(rows, &{&1.detector, &1})
      {:ok, Enum.map(keys, &present(&1, by_key[&1], now))}
    end
  end

  # 截止只由已完成窗口确定，迟重试不能续期旧结果。
  defp stale?("api_" <> _, until, now) do
    DateTime.after?(now, Monitor.Findings.ApiRules.fresh_until(until))
  end

  defp stale?(key, until, now) do
    cadence = if String.starts_with?(key, "mcp_"), do: 900, else: 300
    DateTime.diff(now, until) > cadence + Monitor.Findings.Attempt.default_budget_seconds()
  end

  defp detectors(source) do
    case @detectors[source] do
      nil -> {:error, :invalid_monitor_source}
      keys -> {:ok, keys}
    end
  end

  defp present(key, nil, _now) do
    %{
      detector: key,
      attempt_status: "never_run",
      attempt_id: nil,
      attempt_sequence: 0,
      rule_version: nil,
      attempt_version: nil,
      attempt_started_at: nil,
      attempt_deadline: nil,
      attempt_finished_at: nil,
      attempt_reason: nil,
      attempt_from: nil,
      attempt_until: nil,
      attempt_ingested_before: nil,
      completed_from: nil,
      completed_until: nil,
      completed_ingested_before: nil,
      succeeded_at: nil,
      evaluation_status: nil,
      sample_count: nil
    }
  end

  defp present(key, state, now) do
    fields =
      Map.take(state, [
        :attempt_id,
        :attempt_sequence,
        :attempt_version,
        :attempt_started_at,
        :attempt_deadline,
        :attempt_finished_at,
        :attempt_reason,
        :attempt_from,
        :attempt_until,
        :attempt_ingested_before,
        :completed_from,
        :completed_until,
        :completed_ingested_before,
        :succeeded_at,
        :evaluation_status,
        :sample_count
      ])

    status =
      if state.attempt_status == "running" and not DateTime.before?(now, state.attempt_deadline) do
        "expired"
      else
        state.attempt_status
      end

    fields =
      if state.completed_until &&
           stale?(key, state.completed_until, now) do
        Map.put(fields, :evaluation_status, "stale")
      else
        fields
      end

    Map.merge(fields, %{
      detector: key,
      rule_version: state.detector_version,
      attempt_status: status
    })
  end
end
