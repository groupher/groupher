defmodule GroupherServer.Monitor.Findings.DiagnosticQuery do
  @moduledoc """
  诊断类检测器复用单社区时间窗与检测时的事件证据引用。

      Detector window -> diagnosis rows -> matching evidence
  """

  import Ecto.Query
  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Logs.Model.{Event, Input}
  alias Monitor.Logs.Query, as: LogsQuery
  alias Monitor.Findings.Window

  @scan_limit 10_000

  @doc "独立计数同窗组件事件，正常事件也是已实际检查的输入。"
  def sample_count(window, component) do
    {:ok, Repo.aggregate(events(window, component), :count)}
  end

  @doc "保留历史已确认问题的命令证据身份，恢复须逐一核对这些事实。"
  def command_baseline_refs(window) do
    from(f in Monitor.Findings.Model.Finding,
      where:
        f.environment == ^window.environment and f.scope_key == ^window.scope_key and
          f.detector == "command_pending",
      select: f.evidence_refs
    )
    |> Repo.all()
    |> List.flatten()
    |> Enum.uniq()
  end

  @doc "确认无历史投影问题时，正常投影事件可以形成有效零异常判断。"
  def ticket_baseline_refs(window) do
    from(f in Monitor.Findings.Model.Finding,
      where:
        f.environment == ^window.environment and f.scope_key == ^window.scope_key and
          f.detector == "ticket_projection_failure",
      select: f.evidence_refs
    )
    |> Repo.all()
    |> List.flatten()
    |> Enum.uniq()
  end

  @doc "读取超过观察期且尚需核对回执的 Command 记录。"
  def command_unknown(%Window{} = window, observed_before) do
    refs = command_baseline_refs(window)

    retained = %{
      window
      | from:
          DateTime.add(
            window.until,
            -Application.fetch_env!(:groupher_server, :logger_retention_days),
            :day
          )
    }

    result =
      retained
      |> events("command")
      |> where([e], e.occurred_at >= ^window.from or e.event_id in ^refs)
      |> where([e], e.outcome == "unknown" and e.occurred_at <= ^observed_before)
      |> select(
        [e],
        %{
          event_id: e.event_id,
          occurred_at: e.occurred_at,
          initiator_type: e.initiator_type,
          initiator_key: e.initiator_key,
          command_id: e.command_id,
          operation_ref: e.operation_ref
        }
      )
      |> sample()

    case result do
      {:ok, events} -> {:ok, {events, refs}}
      error -> error
    end
  end

  @doc "分别读取 Ticket 失败和恢复输入，两个方向都使用相同的社区与时间窗。"
  def ticket_attempts(%Window{} = window) do
    refs = ticket_baseline_refs(window)

    retained = %{
      window
      | from:
          DateTime.add(
            window.until,
            -Application.fetch_env!(:groupher_server, :logger_retention_days),
            :day
          )
    }

    failures =
      retained
      |> events("ticket_projection")
      |> where([e], e.occurred_at >= ^window.from or e.event_id in ^refs)
      |> where([e], e.phase == "failed")
      |> join(:left, [e], i in Input,
        on: i.event_id == e.event_id and i.community_id == e.community_id
      )
      |> select([e, i], %{
        event_id: e.event_id,
        occurred_at: e.occurred_at,
        change_id: i.change_id,
        ticket_id: i.ticket_id
      })

    with {:ok, failed} <- sample(failures),
         {:ok, recovered} <- recovered_changes(retained, failed) do
      missing = refs -- Enum.map(failed, & &1.event_id)
      {:ok, {failed, recovered, missing}}
    end
  end

  defp recovered_changes(_window, []), do: {:ok, MapSet.new()}

  defp recovered_changes(window, failed) do
    change_ids = failed |> Enum.map(& &1.change_id) |> Enum.reject(&is_nil/1) |> Enum.uniq()

    window
    |> events("ticket_projection")
    |> where([e], e.phase in ["published", "rebuilt"])
    |> join(:inner, [e], i in Input,
      on: i.event_id == e.event_id and i.community_id == e.community_id
    )
    |> where([_e, i], i.change_id in ^change_ids)
    |> distinct(true)
    |> select([_e, i], i.change_id)
    |> sample()
    |> case do
      {:ok, ids} -> {:ok, MapSet.new(ids)}
      error -> error
    end
  end

  defp events(window, component) do
    days = Application.fetch_env!(:groupher_server, :logger_retention_days)
    retained_after = DateTime.add(window.until, -days, :day)

    from(e in Event,
      where: e.component == ^component,
      where:
        e.occurred_at >= ^window.from and e.occurred_at >= ^retained_after and
          e.occurred_at < ^window.until and
          e.inserted_at < ^window.ingested_before
    )
    |> where([event], event.environment == ^window.environment)
    |> LogsQuery.community_scope(window.community_id || :global)
  end

  defp sample(query) do
    rows = Repo.all(from(row in query, limit: ^(@scan_limit + 1)))

    if length(rows) > @scan_limit do
      {:error, :detector_window_too_large}
    else
      {:ok, rows}
    end
  end

  @doc "返回单社区诊断快照可下钻的公开字段。"
  def evidence(community_id, finding, filter, after_cursor, retained_after, limit) do
    query = GroupherServer.Monitor.Logs.Query.scoped(community_id, filter)

    query
    |> where([e], e.event_id in ^finding.evidence_refs)
    |> where(
      [e],
      e.occurred_at >= ^finding.window_from and e.occurred_at < ^finding.window_until and
        e.inserted_at < ^finding.ingested_before and e.occurred_at >= ^retained_after
    )
    |> after_cursor(after_cursor)
    |> order_by([e], desc: e.occurred_at, desc: e.event_id)
    |> limit(^(limit + 1))
    |> select([e], %{
      event_id: e.event_id,
      community_id: e.community_id,
      occurred_at: e.occurred_at,
      component: e.component,
      event: e.event,
      outcome: e.outcome,
      request_id: e.request_id,
      operation_ref: e.operation_ref,
      receipt_identity: {e.initiator_type, e.initiator_key, e.command_id},
      job_id: e.job_id,
      attempt: e.attempt,
      phase: e.phase,
      error_code: e.error_code,
      level: e.level
    })
    |> Repo.all()
  end

  @doc "检查当前快照是否有证据已经超出留存边界。"
  def evidence_expired?(community_id, finding, retained_after) do
    DateTime.before?(finding.window_from, retained_after) and
      Repo.aggregate(
        Event
        |> LogsQuery.environment_scope()
        |> LogsQuery.community_scope(community_id)
        |> where([e], e.event_id in ^finding.evidence_refs and e.occurred_at >= ^retained_after),
        :count
      ) < length(finding.evidence_refs)
  end

  defp after_cursor(query, nil), do: query

  defp after_cursor(query, {_position, time, id}) do
    where(query, [e], e.occurred_at < ^time or (e.occurred_at == ^time and e.event_id < ^id))
  end

  @doc "按同一输入的 Ticket 与账号条件读取当页投影事件的公开关联。"
  def evidence_inputs(_community_id, [], _filters), do: %{}

  def evidence_inputs(community_id, refs, filters) do
    query =
      from(i in Input,
        where: i.event_id in ^refs,
        order_by: [asc: i.event_id, asc: i.ticket_id],
        select:
          {i.event_id,
           %{ticket_id: i.ticket_id, operation_ref: i.operation_ref, change_id: i.change_id}}
      )

    [:ticket_id, :initiator_key]
    |> Enum.reduce(LogsQuery.community_scope(query, community_id), fn field, acc ->
      case Map.get(filters, field) do
        nil -> acc
        value -> where(acc, [i], field(i, ^field) == ^value)
      end
    end)
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  @doc "按不再分配的变更 ID 读取当前已恢复的证据输入。"
  def evidence_recovered(_community_id, [], _from, _before), do: MapSet.new()

  def evidence_recovered(community_id, changes, from_time, before_time) do
    from(e in Event,
      join: i in Input,
      on: i.event_id == e.event_id and i.community_id == e.community_id,
      where:
        e.component == "ticket_projection" and
          e.phase in ["published", "rebuilt"] and e.occurred_at >= ^from_time and
          e.inserted_at < ^before_time and i.change_id in ^changes,
      distinct: true,
      select: i.change_id
    )
    |> LogsQuery.environment_scope()
    |> LogsQuery.community_scope(community_id)
    |> Repo.all()
    |> MapSet.new()
  end
end
