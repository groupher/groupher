defmodule GroupherServer.Messaging.NotificationAccess do
  @moduledoc """
  按当前权威来源复核一批站内事实。缺失的来源合同拒绝整批。

      候选事实 -> 来源领域 -> 当前可见集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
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

      with {:ok, :invalidated} <-
             NotificationScan.invalidate_access_in_transaction([recipient], now) do
        hide_removed_relation(payload)
      end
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
    with {:ok, visible} <- visible(recipient, ids) do
      {:ok, revision(recipient), visible}
    end
  end

  @doc "隔离核验器。调用方持有收件人锁时，按原事实复核关注和共同作者请求。"
  def scoped_authorizer(recipient) do
    fn
      :facts, ids ->
        scoped_facts(recipient, ids)

      :versions, versions ->
        CMS.verify_article_inbox_community_versions(
          Map.new(versions, fn {id, version} -> {String.to_integer(id), version} end)
        )
    end
  end

  defp revision(recipient) do
    query =
      from(r in "inbox_revisions", where: r.recipient_id == ^recipient, select: r.access_revision)

    Repo.one(query, prefix: "messaging") || 1
  end

  @doc "只读取本人仍有效的原事实，结果不返回未授权内容。"
  def visible(recipient, ids)
      when is_integer(recipient) and is_list(ids) and length(ids) <= 500 do
    rows = facts(recipient, ids)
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

  defp facts(_recipient, []), do: []

  defp facts(recipient, ids) do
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

    Repo.all(query, prefix: "messaging")
  end

  defp scoped_facts(recipient, ids) when is_list(ids) and length(ids) <= 500 do
    rows = facts(recipient, ids)
    {follows, requests} = Enum.split_with(rows, &(source(&1) == :follow))

    with true <- length(rows) == length(Enum.uniq(ids)),
         {:ok, follow_ids} <- follow_access(recipient, follows),
         {:ok, request_ids, versions} <- request_access(recipient, requests) do
      proofs = Map.merge(Map.new(follows, &{&1.notice_id, %{}}), versions)
      {:ok, revision(recipient), MapSet.union(follow_ids, request_ids), proofs}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp request_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp request_access(recipient, rows) do
    occurrences =
      for %{scope: {"shared", 0}, occurrence: {"request", ref}, notice_id: notice} <- rows,
          {:ok, occurrence} <- [parse_co_author(ref)],
          do: {notice, occurrence}

    with true <- length(occurrences) == length(rows),
         %User{} = actor <- Repo.get(User, recipient),
         {:ok, proof} <-
           CMS.article_co_author_inbox_proofs(actor, Enum.map(occurrences, &elem(&1, 1))) do
      visible =
        for {notice, occurrence} <- occurrences,
            {true, _} <- [Map.get(proof, occurrence)],
            into: MapSet.new(),
            do: notice

      {:ok, visible,
       Map.new(occurrences, fn {notice, occurrence} ->
         {notice, elem(Map.fetch!(proof, occurrence), 1)}
       end)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp parse_co_author(ref) do
    with ["article_co_author", id, revision, event] <- String.split(ref, ":"),
         {number, ""} when number > 0 <- Integer.parse(revision),
         event when not is_nil(event) <-
           Enum.find([:created, :decided, :cancelled, :expired], &(to_string(&1) == event)) do
      {:ok, {id, number, event}}
    else
      _ -> {:error, :unavailable}
    end
  end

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
