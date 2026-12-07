defmodule GroupherServer.CMS.Logs.Store do
  @moduledoc """
  社区诊断事件的持久化入口。写入者提供稳定事件 ID，重投保持原记录。

      请求 / Receipt / worker -> Logger -> PostgreSQL
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Logs.Model.{Event, ReadAudit}

  @doc """
  保存事件，重复 ID 返回数据库中原事件。

  ## Examples

      record(%{event_id: id, community_id: community.id, component: "command",
        event: "command.completed", level: "info", outcome: "committed"})
  """
  def record(attrs) do
    attrs = Map.put_new(attrs, :occurred_at, DateTime.utc_now() |> DateTime.truncate(:second))
    changeset = Event.changeset(%Event{}, attrs)

    options = if Repo.in_transaction?(), do: [mode: :savepoint], else: []

    case Repo.insert(changeset, options) do
      {:ok, event} -> {:ok, event}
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
      case Repo.get(Event, Ecto.Changeset.get_field(changeset, :event_id)) do
        nil -> {:error, changeset}
        event -> {:ok, event}
      end
    else
      {:error, changeset}
    end
  end

  @doc """
  按固定上限清理过期事件，外键同时清理关联明细。

  ## Examples

      prune(DateTime.utc_now() |> DateTime.add(-30, :day), 1000)
  """
  def prune(cutoff, limit) when is_integer(limit) and limit > 0 and limit <= 10_000 do
    expired =
      from(e in Event,
        where: e.occurred_at < ^cutoff,
        order_by: [e.occurred_at, e.event_id],
        limit: ^limit,
        select: e.event_id
      )

    {count, _} = Repo.delete_all(from(e in Event, where: e.event_id in subquery(expired)))

    audit_ids =
      from(a in ReadAudit,
        where: a.occurred_at < ^cutoff,
        order_by: [a.occurred_at, a.event_id],
        limit: ^limit,
        select: a.event_id
      )

    {audits, _} =
      Repo.delete_all(from(a in ReadAudit, where: a.event_id in subquery(audit_ids)))

    {:ok, %{events: count, audits: audits, more?: count == limit or audits == limit}}
  end
end
