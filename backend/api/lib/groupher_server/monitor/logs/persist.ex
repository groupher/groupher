defmodule GroupherServer.Monitor.Logs.Persist do
  @moduledoc """
  社区日志事件的持久化入口。写入者提供稳定事件 ID，重投保持原记录。

      请求 / Receipt / worker -> Monitor -> PostgreSQL
  """
  import Ecto.Query

  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Logs.Model.{Event, Input, ReadAudit}

  @doc """
  保存事件，重复 ID 返回数据库中原事件。

  ## Examples

      record(%{event_id: id, community_id: community.id, component: "command",
        event: "command.completed", level: "info", outcome: "committed"})
  """
  def record(attrs) do
    Monitor.Logs.Health.activity(attrs)
    result = with {:ok, {event, _state}} <- insert_event(attrs), do: {:ok, event}
    Monitor.Logs.Health.result(result, attrs)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Monitor.Logs.Health.failure(attrs, :database_unavailable)
      reraise error, __STACKTRACE__
  end

  @doc "在确认事务内保存事件及其输入，重投保留原快照。"
  def record_ticket_projection(%{component: "ticket_projection"} = attrs, inputs) do
    Monitor.Logs.Health.activity(attrs)

    result =
      if Repo.in_transaction?() do
        with {:ok, {event, state}} <- insert_event(attrs) do
          if state == :created do
            inputs
            |> Stream.map(
              &Map.merge(&1, %{event_id: event.event_id, community_id: event.community_id})
            )
            |> Stream.chunk_every(1000)
            |> Enum.each(&Repo.insert_all(Input, &1, on_conflict: :nothing))
          end

          {:ok, event}
        end
      else
        {:error, :transaction_required}
      end

    Monitor.Logs.Health.result(result, attrs)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] ->
      Monitor.Logs.Health.failure(attrs, :database_unavailable)
      reraise error, __STACKTRACE__
  end

  defp insert_event(attrs) do
    attrs = Map.put_new(attrs, :occurred_at, DateTime.utc_now() |> DateTime.truncate(:second))

    changeset =
      Event.changeset(%Event{environment: Monitor.Findings.Window.environment()}, attrs)

    case Repo.insert(changeset, write_options()) do
      {:ok, event} -> {:ok, {event, :created}}
      {:error, changeset} -> existing_event_or_error(changeset)
    end
  end

  defp existing_event_or_error(changeset) do
    duplicate? =
      Enum.any?(changeset.errors, fn
        {:event_id, {_message, metadata}} -> metadata[:constraint] == :unique
        _ -> false
      end)

    if duplicate? do
      case Repo.get_by(Event,
             event_id: Ecto.Changeset.get_field(changeset, :event_id),
             environment: Monitor.Findings.Window.environment()
           ) do
        nil -> {:error, changeset}
        event -> {:ok, {event, :existing}}
      end
    else
      {:error, changeset}
    end
  end

  @doc "保存经过裁剪的日志读取审计。"
  def audit(community_id, actor_id, action, filter, outcome) do
    Repo.insert(
      %ReadAudit{
        environment: Monitor.Findings.Window.environment(),
        community_id: community_id,
        actor_id: actor_id,
        action: Atom.to_string(action),
        outcome: outcome,
        occurred_at: DateTime.utc_now() |> DateTime.truncate(:second),
        filter:
          filter
          |> Map.take([
            :login,
            :component,
            :level,
            :request_id,
            :ticket_id,
            :finding_id,
            :include_inactive,
            :sort
          ])
          |> Map.new(fn {key, value} -> {Atom.to_string(key), value} end)
      },
      write_options()
    )
  end

  defp write_options do
    if Repo.in_transaction?(), do: [mode: :savepoint], else: []
  end

  @doc """
  按固定上限清理过期事件，外键同时清理关联明细。

  ## Examples

      prune(event_cutoff, audit_cutoff, 1000)
  """
  def prune(event_cutoff, audit_cutoff, limit)
      when is_integer(limit) and limit > 0 and limit <= 10_000 do
    environment = Monitor.Findings.Window.environment()

    expired =
      from(e in Event,
        where: e.environment == ^environment and e.occurred_at < ^event_cutoff,
        order_by: [e.occurred_at, e.event_id],
        limit: ^limit,
        select: e.event_id
      )

    {count, _} = Repo.delete_all(from(e in Event, where: e.event_id in subquery(expired)))

    audit_ids =
      from(a in ReadAudit,
        where: a.environment == ^environment and a.occurred_at < ^audit_cutoff,
        order_by: [a.occurred_at, a.event_id],
        limit: ^limit,
        select: a.event_id
      )

    {audits, _} =
      Repo.delete_all(from(a in ReadAudit, where: a.event_id in subquery(audit_ids)))

    {:ok, %{events: count, audits: audits, more?: count == limit or audits == limit}}
  end
end
