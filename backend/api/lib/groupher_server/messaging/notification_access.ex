defmodule GroupherServer.Messaging.NotificationAccess do
  @moduledoc """
  按当前权威来源复核一批站内事实。缺失的来源合同拒绝整批。

      候选事实 -> 来源领域 -> 当前可见集合
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias Messaging.{NotificationScan, NotificationSnapshot, NotificationStore}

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

  @doc "收件人锁内核对关注、原请求与社区首发，校验当前社区版本。"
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
         true <- Enum.all?(Map.keys(grouped), &(&1 == :follow)),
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
        join: message in "messages",
        on: message.id == m.message_id and message.recipient_id == n.recipient_id,
        where: n.recipient_id == ^recipient and n.id in ^ids and is_nil(n.withdrawn_at),
        left_join: reason in "notice_reasons",
        on: reason.notice_id == n.id and reason.type == "request" and is_nil(reason.revoked_at),
        select: %{
          reason_ref: reason.instance_ref,
          group: {message.group_type, message.target_type, message.target_ref},
          stream: message.stream,
          shape: message.shape,
          notice_id: n.id,
          actor_id: m.actor_id,
          occurred_at: n.occurred_at,
          scope: {n.scope_type, n.scope_ref},
          occurrence: {n.occurrence_type, n.occurrence_ref}
        }
      )

    Repo.all(query, prefix: "messaging")
  end

  defp scoped_facts(recipient, ids)
       when is_integer(recipient) and recipient > 0 and is_list(ids) and length(ids) <= 500 do
    rows = facts(recipient, ids)
    {follows, other} = Enum.split_with(rows, &(source(&1) == :follow))
    {publications, rest} = Enum.split_with(other, &(source(&1) == :publication))
    {interactions, rest} = Enum.split_with(rest, &(source(&1) == :interaction))
    {tickets, rest} = Enum.split_with(rest, &(source(&1) == :ticket))
    {comments, requests} = Enum.split_with(rest, &(source(&1) == :comment))

    with true <- Repo.in_transaction?() and length(rows) == length(Enum.uniq(ids)),
         {:ok, follow_ids} <- follow_access(recipient, follows),
         {:ok, publication_ids, publication_versions} <-
           publication_access(recipient, publications),
         {:ok, interaction_ids, interaction_versions} <-
           interaction_access(recipient, interactions),
         {:ok, ticket_ids, ticket_versions} <- ticket_access(recipient, tickets),
         {:ok, comment_ids, comment_versions} <- comment_access(recipient, comments),
         {:ok, request_ids, versions} <- request_access(recipient, requests) do
      proofs =
        Map.new(follows, &{&1.notice_id, %{}})
        |> Map.merge(versions)
        |> Map.merge(publication_versions)
        |> Map.merge(interaction_versions)
        |> Map.merge(ticket_versions)
        |> Map.merge(comment_versions)

      visible =
        follow_ids
        |> MapSet.union(request_ids)
        |> MapSet.union(publication_ids)
        |> MapSet.union(interaction_ids)
        |> MapSet.union(ticket_ids)
        |> MapSet.union(comment_ids)

      {:ok, revision(recipient), visible, proofs}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp scoped_facts(_, _), do: {:error, :unavailable}

  defp comment_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp comment_access(recipient, rows) do
    ids = Enum.map(rows, & &1.notice_id)

    confirmed =
      Repo.all(
        from(r in "notice_reasons",
          where: r.notice_id in ^ids and is_nil(r.revoked_at) and not is_nil(r.confirmed_at),
          select: {r.notice_id, r.type, r.instance_ref, r.inbox_generation}
        ),
        prefix: "messaging"
      )
      |> Enum.group_by(&elem(&1, 0), fn {_, type, ref, generation} -> {type, ref, generation} end)

    candidates = Enum.map(rows, &Map.put(&1, :reasons, Map.get(confirmed, &1.notice_id, [])))
    CMS.comment_inbox_proofs(recipient, candidates)
  end

  defp ticket_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp ticket_access(recipient, rows) do
    ids = Enum.map(rows, & &1.notice_id)

    reasons =
      Repo.all(
        from(r in "notice_reasons",
          where: r.notice_id in ^ids and is_nil(r.revoked_at),
          select: {r.notice_id, r.type, r.instance_ref, r.inbox_generation}
        ),
        prefix: "messaging"
      )

    evidence = Enum.group_by(reasons, &elem(&1, 0))

    with true <- length(reasons) == length(rows),
         true <-
           Enum.all?(rows, fn row ->
             match?([{_, "ticket", _, _}], evidence[row.notice_id])
           end) do
      candidates =
        Enum.map(rows, fn row ->
          [{_, _, ref, sequence}] = evidence[row.notice_id]
          Map.merge(row, %{reason_ref: ref, sequence: sequence})
        end)

      CMS.ticket_inbox_proofs(recipient, candidates)
    else
      _ -> {:error, :unavailable}
    end
  end

  defp interaction_access(_, []), do: {:ok, MapSet.new(), %{}}
  defp interaction_access(recipient, rows), do: CMS.interaction_inbox_proofs(recipient, rows)

  defp publication_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp publication_access(recipient, rows) do
    NotificationSnapshot.authorized(recipient, {:scoped, Enum.map(rows, & &1.notice_id)})
  end

  @doc "已核实来源的请求只在收件人锁内消费。终态结果无读权限时只收回旧发生。"
  def record_request_fact_in_transaction(%{source: {:request, _, _, _, _, _}} = fact, state)
      when state in [:current, :superseded] do
    if Repo.in_transaction?() do
      deliver_request(fact, state)
    else
      {:error, :transaction_required}
    end
  end

  defp deliver_request(fact, :superseded) do
    NotificationStore.withdraw(Map.put(fact, :proof, :withdrawn))
  end

  defp deliver_request(fact, :current) do
    {:request, type, id, revision, event, action} = fact.source
    {scope, scope_ref} = fact.scope
    ref = "#{type}:#{id}:#{revision}:#{event}"

    row = %{
      notice_id: ref,
      scope: {Atom.to_string(scope), scope_ref},
      occurrence: {"request", ref},
      actor_id: fact.actor_id,
      occurred_at: fact.occurred_at,
      reason_ref: "#{ref}:#{action}"
    }

    with {:ok, visible, _} <- request_access(fact.recipient_id, [row]) do
      if MapSet.member?(visible, ref) do
        NotificationStore.create_batch([Map.put(fact, :proof, :confirmed)])
      else
        {:ok, :suppressed}
      end
    end
  end

  defp request_access(_, []), do: {:ok, MapSet.new(), %{}}

  defp request_access(recipient, rows) do
    with {:ok, groups} <- group_requests(rows),
         {:ok, _} <- CMS.verify_request_inbox_sources(recipient, rows),
         %User{} = actor <- Repo.get(User, recipient),
         {:ok, article} <- request_proofs(actor, groups, :article_co_author),
         {:ok, community} <- request_proofs(actor, groups, :community_admin) do
      proof = Map.merge(article, community)

      visible =
        for {notice, {true, _}} <- proof, into: MapSet.new(), do: notice

      {:ok, visible, Map.new(proof, fn {notice, {_, versions}} -> {notice, versions} end)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp group_requests(rows) do
    Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, groups} ->
      case parse_request(row) do
        {:ok, type, occurrence} ->
          item = {row.notice_id, occurrence}
          {:cont, {:ok, Map.update(groups, type, [item], &[item | &1])}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp request_proofs(actor, groups, type) do
    case Map.get(groups, type, []) do
      [] ->
        {:ok, %{}}

      notices ->
        keys = Enum.map(notices, &elem(&1, 1))

        with {:ok, proofs} <- load_request_proofs(actor, type, keys),
             true <- Enum.all?(keys, &Map.has_key?(proofs, &1)) do
          {:ok, Map.new(notices, fn {notice, key} -> {notice, Map.fetch!(proofs, key)} end)}
        else
          _ -> {:error, :unavailable}
        end
    end
  end

  defp load_request_proofs(actor, :article_co_author, keys) do
    CMS.article_co_author_inbox_proofs(actor, keys)
  end

  defp load_request_proofs(actor, :community_admin, keys) do
    CMS.community_admin_inbox_proofs(actor, keys)
  end

  defp parse_request(%{scope: {"shared", 0}, occurrence: {"request", ref}}) do
    with {:ok, {id, revision, event}} <- parse_occurrence(ref, "article_co_author") do
      {:ok, :article_co_author, {id, revision, event}}
    end
  end

  defp parse_request(%{scope: {"community", id}, occurrence: {"request", ref}}) when id > 0 do
    with {:ok, {request, revision, event}} <- parse_occurrence(ref, "community_admin") do
      {:ok, :community_admin, {request, id, revision, event}}
    end
  end

  defp parse_request(_), do: {:error, :unavailable}

  defp parse_occurrence(ref, type) do
    with [^type, id, revision, event] <- String.split(ref, ":"),
         {:ok, ^id} <- Ecto.UUID.cast(id),
         {number, ""} when number in 1..9_223_372_036_854_775_807 <- Integer.parse(revision),
         true <- Integer.to_string(number) == revision,
         event when not is_nil(event) <-
           Enum.find([:created, :decided, :cancelled, :expired], &(to_string(&1) == event)) do
      {:ok, {id, number, event}}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp source(%{scope: {"none", 0}, occurrence: {"follow", _}}), do: :follow

  defp source(%{scope: {"community", id}, occurrence: {"publication", _}}) when id > 0 do
    :publication
  end

  # CMS 事实须等待对应范围的权威修订，账户关系修订不能代替。
  defp source(%{occurrence: {type, _}}) when type in ["comment", "edit"], do: :comment
  defp source(%{occurrence: {"ticket", _}}), do: :ticket
  defp source(%{occurrence: {"interaction", _}}), do: :interaction
  defp source(_), do: :unknown

  defp follow_access(_, []), do: {:ok, MapSet.new()}

  defp follow_access(recipient, rows) do
    candidates =
      for %{occurrence: {"follow", ref}} = row <- rows,
          {id, ""} <- [Integer.parse(ref)],
          id in 1..9_223_372_036_854_775_807,
          Integer.to_string(id) == ref do
        Map.put(row, :relation_ref, id)
      end

    if length(candidates) == length(rows) do
      Accounts.visible_follow_notices(recipient, candidates)
    else
      {:error, :unavailable}
    end
  end
end
