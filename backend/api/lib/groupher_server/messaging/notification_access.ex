defmodule GroupherServer.Messaging.NotificationAccess do
  @moduledoc """
  按当前权威来源复核一批站内事实。缺失的来源合同拒绝整批。

      候选事实 -> 来源领域 -> 当前可见集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Messaging, Repo}
  alias Messaging.{NotificationScan, NotificationStore}

  @doc "原关系撤销在收件人锁内推进授权修订。独立新增仅进入下一轮成员水位。"
  def changed_in_transaction(:user_followed, %{recipient: recipient})
      when is_integer(recipient) and recipient > 0 do
    if Repo.in_transaction?(), do: {:ok, :appended}, else: {:error, :transaction_required}
  end

  def changed_in_transaction(:user_unfollowed, %{recipient: recipient} = payload)
      when is_integer(recipient) and recipient > 0 do
    if Repo.in_transaction?() do
      now = DateTime.utc_now()
      NotificationScan.invalidate(recipient, now)
      query = from(r in "inbox_revisions", where: r.recipient_id == ^recipient)
      {1, _} = Repo.update_all(query, [inc: [access_revision: 1]], prefix: "messaging")
      hide_removed_relation(payload)
    else
      {:error, :transaction_required}
    end
  end

  defp hide_removed_relation(payload) do
    event = %{
      recipient_id: payload.recipient,
      actor_id: payload.actor,
      source: {:follow, payload.relation_ref},
      scope: {:none, 0},
      occurred_at: DateTime.from_unix!(payload.created),
      proof: :hidden
    }

    # 尚未投递时没有可隐藏的行。终局记录仍由原事件消费者负责。
    case NotificationStore.visibility(event) do
      {:ok, result} when result in [:hidden, :unavailable] -> {:ok, :invalidated}
      {:error, _} = error -> error
    end
  end

  @doc "在收件人锁内读取当前授权版本，首次变更前为初始代次。"
  def authorize(recipient, ids) do
    query =
      from(r in "inbox_revisions", where: r.recipient_id == ^recipient, select: r.access_revision)

    revision = Repo.one(query, prefix: "messaging") || 1

    with {:ok, visible} <- visible(recipient, ids) do
      {:ok, revision, visible}
    end
  end

  @doc "只读取本人仍有效的原事实，结果不返回未授权内容。"
  def visible(recipient, ids)
      when is_integer(recipient) and is_list(ids) and length(ids) <= 500 do
    query =
      from(n in "notice_facts",
        join: m in "message_members",
        on: m.notice_id == n.id and m.active and m.recipient_id == n.recipient_id,
        where: n.recipient_id == ^recipient and n.id in ^ids and is_nil(n.withdrawn_at),
        select: %{
          notice_id: n.id,
          actor_id: m.actor_id,
          occurred_at: n.occurred_at,
          scope: {n.scope_type, n.scope_ref},
          occurrence: {n.occurrence_type, n.occurrence_ref}
        }
      )

    rows = Repo.all(query, prefix: "messaging")
    grouped = Enum.group_by(rows, &source/1)

    with true <- length(rows) == length(Enum.uniq(ids)),
         false <- Map.has_key?(grouped, :unknown),
         {:ok, follows} <- follow_access(recipient, Map.get(grouped, :follow, [])) do
      {:ok, follows}
    else
      _ -> {:error, :unavailable}
    end
  end

  def visible(_, _), do: {:error, :unavailable}

  defp source(%{scope: {"none", 0}, occurrence: {"follow", _}}), do: :follow
  # CMS 事实须等待对应范围的权威修订，账户关系修订不能代替。
  defp source(_), do: :unknown

  defp follow_access(_, []), do: {:ok, MapSet.new()}

  defp follow_access(recipient, rows) do
    candidates =
      for %{occurrence: {"follow", ref}} = row <- rows do
        Map.put(row, :relation_ref, String.to_integer(ref))
      end

    Accounts.visible_follow_notices(recipient, candidates)
  end
end
