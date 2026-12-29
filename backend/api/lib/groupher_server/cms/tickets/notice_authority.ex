defmodule GroupherServer.CMS.Tickets.NoticeAuthority do
  @moduledoc """
  在同一 Ticket 范围核对公开资格及原 Post 身份。角色固定到原来源关系和连续绑定。

      Ticket -> public Gate -> Post author / comment participant
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Activity, CMS, Repo}
  alias Accounts.Model.User
  alias Activity.Model.TicketLog
  alias CMS.Communities.PrivateMembers
  alias CMS.Gate.Context.Scope
  alias CMS.Model.{Article, ArticleBinding, ArticleReviewBlock, Author, BindingInstance}
  alias CMS.Model.{Comment, CommandReceipt, TicketState, TicketUpdate, Community}
  alias CMS.Tickets.{Model.Source, PublicPosts}

  @doc "只允许受信用户命令产生的公开 Ticket 事实。"
  def original(%TicketLog{} = activity, %User{} = actor, operation)
      when activity.action in [:published, :work_status_changed] do
    if activity.operation_ref == operation and activity.actor_type == :user and
         activity.actor_ref == actor.login do
      {:ok, facts(activity, activity.action, activity.event_ref, activity.occurred_at, actor.id)}
    else
      {:error, :invalid_ticket_notice}
    end
  end

  def original(%TicketUpdate{visibility: :public} = update, %User{} = actor, operation) do
    activity = Repo.get_by(TicketLog, operation_ref: operation, article_id: update.ticket_id)

    if update.author_id == actor.id and matches_update?(activity, update) do
      {:ok, facts(activity, :ticket_update, update.id, update.published_at, actor.id)}
    else
      {:error, :invalid_ticket_notice}
    end
  end

  def original(_, _, _), do: {:error, :invalid_ticket_notice}

  defp facts(activity, type, ref, time, actor_id) do
    %{
      ticket_ref: activity.article_id,
      action: Atom.to_string(type),
      occurrence_ref: ref,
      activity_ref: activity.event_ref,
      sequence: activity.record_sequence,
      actor_id: actor_id,
      occurred_at: time
    }
  end

  defp matches_update?(%TicketLog{} = activity, update) do
    expected =
      if update.supersedes_id, do: :public_update_superseded, else: :public_update_published

    activity.action == expected and activity.actor_type == :user and
      activity.payload["update_id"] == update.id and
      activity.payload["supersedes_id"] == update.supersedes_id
  end

  defp matches_update?(_, _), do: false

  @doc "校验原 Ticket 活动及连续绑定，角色名单不作为订阅授权。"
  def verify_subscription(%{type: :subs_ticket_scan, payload: data, meta: meta}) do
    original = Map.merge(data, %{ticket_ref: data.target_ref, occurrence_ref: data.origin_ref})

    with true <- Repo.in_transaction?(),
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <-
           instance.article_id == data.target_ref and instance.community_ref == data.community_ref,
         {:ok, :pass} <-
           CMS.Articles.MutationLock.admit([data.target_ref], [instance.community_id], :exclusive),
         {:ok, state} <- verify(original, meta),
         %Community{} = community <- Repo.get(Community, instance.community_id),
         {:ok, boundary} <- PrivateMembers.boundary(community.id),
         true <- valid_boundary?(boundary, data[:private_boundary]),
         viewer = if(boundary > 0, do: Repo.get!(User, community.user_id)),
         {:ok, current} <-
           subscription_binding(data.target_ref, community, viewer, data[:private_boundary]) do
      if state == :current and current == instance do
        {:ok, :current}
      else
        {:ok, :terminated}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  defp valid_boundary?(0, nil), do: true

  defp valid_boundary?(current, original),
    do: is_integer(original) and original > 0 and original <= current

  @doc "读取原 Ticket 活动、当前 Gate 和连续绑定，不获取写锁。"
  def subscription_proof(%{type: :subs_ticket_scan, payload: data, meta: meta}, match) do
    original = Map.merge(data, %{ticket_ref: data.target_ref, occurrence_ref: data.origin_ref})

    with true <- match.target_ref == data.target_ref and match.scope_ref == data.scope_ref,
         true <-
           match.operation_ref == meta.operation_ref and match.occurred_at == meta.occurred_at,
         true <-
           match.selection_ref == data.activity_ref and match.occurrence_ref == data.origin_ref,
         true <-
           match.community_ref == data.community_ref and match.rule_boundary == data.boundary,
         true <- match.private_boundary == data[:private_boundary],
         true <-
           match.post_generation == data.generation and
             match.post_enabled_from_boundary == data.enabled_from,
         {:ok, state} <- verify(original, meta),
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         %Community{} = site <- Repo.get(Community, instance.community_id),
         %User{} = viewer <- Repo.get(User, match.recipient_id),
         {:ok, boundary} <- PrivateMembers.boundary(site.id),
         true <- valid_boundary?(boundary, data[:private_boundary]),
         {:ok, current} <-
           subscription_binding(data.target_ref, site, viewer, data[:private_boundary]) do
      eligible =
        case data[:private_boundary] do
          nil ->
            is_nil(match.member_id)

          original ->
            is_integer(match.member_id) and
              PrivateMembers.verify(site.id, viewer.id, original, match.member_id) ==
                {:ok, :eligible}
        end

      access =
        if state == :current and current == instance and eligible, do: :public, else: :terminated

      {:ok, %{access: access, actor_id: data.actor_id, versions: %{}}}
    else
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  @doc "核对受信命令主体、原活动、原公开更新和终止记录。"
  def verify(data, meta) do
    activity = Repo.get_by(TicketLog, event_ref: data.activity_ref)
    receipt = Repo.get_by(CommandReceipt, operation_ref: meta.operation_ref)

    with {:ok, state} <- verify_evidence(data, meta, activity, receipt, :single) do
      if state == :current and not withdrawn?(activity) do
        {:ok, :current}
      else
        {:ok, :terminated}
      end
    end
  end

  defp verify_evidence(data, meta, %TicketLog{} = activity, receipt, updates) do
    with true <-
           activity.operation_ref == meta.operation_ref and activity.article_id == data.ticket_ref and
             activity.record_sequence == data.sequence and activity.actor_type == :user,
         %CommandReceipt{initiator_type: "user", initiator_key: actor} <- receipt,
         true <- actor == Integer.to_string(data.actor_id) do
      verify_action(data, meta, activity, updates)
    else
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  defp verify_evidence(_, _, _, _, _), do: {:error, :invalid_ticket_notice}

  defp update_evidence(:single, id) do
    {Repo.get(TicketUpdate, id),
     Repo.exists?(from(u in TicketUpdate, where: u.supersedes_id == ^id))}
  end

  defp update_evidence({updates, replaced}, id), do: {updates[id], MapSet.member?(replaced, id)}

  defp verify_action(%{action: "ticket_update"} = data, meta, activity, updates) do
    case update_evidence(updates, data.occurrence_ref) do
      {%TicketUpdate{visibility: :public} = update, replaced?} ->
        if update.author_id == data.actor_id and update.ticket_id == data.ticket_ref and
             update.published_at == meta.occurred_at and matches_update?(activity, update) do
          if replaced? do
            {:ok, :terminated}
          else
            {:ok, :current}
          end
        else
          {:error, :invalid_ticket_notice}
        end

      _ ->
        {:error, :invalid_ticket_notice}
    end
  end

  defp verify_action(data, meta, activity, _) do
    if data.action == Atom.to_string(activity.action) and
         data.occurrence_ref == activity.event_ref and
         meta.occurred_at == activity.occurred_at do
      {:ok, :current}
    else
      {:error, :invalid_ticket_notice}
    end
  end

  defp withdrawn?(activity) do
    Repo.exists?(
      from(l in TicketLog,
        where:
          l.article_id == ^activity.article_id and l.action == :moved_to_draft and
            l.record_sequence > ^activity.record_sequence
      )
    )
  end

  @doc "读取唯一活动范围，校验 Ticket 公共 Gate 和全部审核阻断。"
  def ticket_scope(ticket_id, community, viewer) do
    with {:ok, instances} <- ticket_scopes([ticket_id], community, viewer) do
      {:ok, Map.get(instances, ticket_id, :unavailable)}
    end
  end

  defp ticket_scopes(ids, community, viewer, mode \\ :public) do
    context =
      if mode == :subscription,
        do: Scope.Ticket.subscription(community),
        else: Scope.Ticket.public(community)

    with {:ok, tickets} <- CMS.Gate.scope(TicketState, viewer, :read, context) do
      query =
        from([ticket_state: state, ticket_binding: binding] in tickets,
          join: instance in BindingInstance,
          on:
            instance.physical_binding_id == binding.id and instance.article_id == state.article_id and
              instance.community_id == ^community.id and instance.community_ref == ^community.ref and
              is_nil(instance.closed_at),
          where: state.article_id in ^ids,
          where:
            not exists(
              from(b in ArticleReviewBlock,
                where:
                  b.article_id == parent_as(:ticket_state).article_id and is_nil(b.resolved_at),
                select: 1
              )
            ),
          select: instance
        )

      {:ok, Map.new(Repo.all(query), &{&1.article_id, &1})}
    end
  end

  @doc "按社区内编号定位订阅目标，由本人选择入口继续复核可见性。"
  def subscription_article(site, inner_id, actor) do
    with {:ok, tickets} <-
           CMS.Gate.scope(TicketState, actor, :read, Scope.Ticket.subscription(site)),
         %Article{} = article <-
           tickets
           |> where([ticket_binding: b], b.inner_id == ^inner_id)
           |> select([ticket_article: a], a)
           |> Repo.one() do
      {:ok, %{article | community: site}}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  @doc "私有订阅只使用成员可读的已发布用户 Ticket，角色名单仍走公开范围。"
  def subscription_binding(id, site, viewer, nil), do: ticket_scope(id, site, viewer)

  def subscription_binding(id, site, %User{} = viewer, boundary)
      when is_integer(boundary) and boundary > 0 do
    with {:ok, instances} <- ticket_scopes([id], site, viewer, :subscription) do
      {:ok, Map.get(instances, id, :unavailable)}
    end
  end

  @doc "读取可见来源对应的真实作者与评论角色，保留全部独立依据。"
  def roles(ticket, community, viewer) do
    with {:ok, by_ticket} <- roles_by_ticket([ticket], community, viewer) do
      {:ok, Map.get(by_ticket, ticket, %{})}
    end
  end

  defp roles_by_ticket(tickets, community, viewer) do
    with {:ok, public} <- PublicPosts.ids_query(community.id),
         %Ecto.Query{} = comments <-
           CMS.Gate.scope(
             Comment,
             nil,
             :list,
             Scope.Comment.for_thread(:post, community_id: community.id)
           ) do
      links =
        from(s in Source,
          join: b in ArticleBinding,
          on: b.article_id == s.post_id and b.community_id == ^community.id,
          join: i in BindingInstance,
          on:
            i.physical_binding_id == b.id and i.article_id == b.article_id and
              i.community_id == b.community_id and i.community_ref == ^community.ref and
              is_nil(i.closed_at),
          where: s.ticket_id in ^tickets and s.type == :post and s.post_id in subquery(public),
          select: %{ticket: s.ticket_id, link: s.id, post: s.post_id, scope: i.id}
        )

      authors =
        from(l in subquery(links),
          join: a in Article,
          on: a.id == l.post,
          join: author in Author,
          on: author.id == a.author_id,
          select: {l.ticket, author.user_id, l.post, l.link, l.scope}
        )

      commenters =
        from([c, gate_comment_lifecycle: lifecycle] in comments,
          join: l in subquery(links),
          on: c.article_id == l.post,
          where: lifecycle.state == :visible,
          select: {l.ticket, c.author_id, l.post, l.link, l.scope, c.id}
        )

      {authors, commenters} =
        if viewer do
          {where(authors, [_, _, author], author.user_id == ^viewer.id),
           where(commenters, [comment], comment.author_id == ^viewer.id)}
        else
          {authors, commenters}
        end

      authors =
        Repo.all(authors)
        |> Enum.map(fn {ticket, id, post, link, scope} ->
          {ticket, id, [post, link, scope, "author"]}
        end)

      commenters =
        Repo.all(commenters)
        |> Enum.map(fn {ticket, id, post, link, scope, comment_id} ->
          {ticket, id, [post, link, scope, "comment", comment_id]}
        end)

      grouped = Enum.group_by(authors ++ commenters, &elem(&1, 0))

      {:ok,
       Map.new(grouped, fn {ticket, rows} ->
         {ticket, Enum.group_by(rows, &elem(&1, 1), &elem(&1, 2))}
       end)}
    else
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  alias CMS.Articles.MutationLock
  alias CMS.Tickets.NoticeFact

  @doc "一批原事件只加载一次活动、回执和公开更新，每社区复用同一 Gate 与角色集合。"
  def current_many(sources, scopes, viewer) do
    {paged, simple} =
      Enum.split_with(sources, fn {_, event} ->
        NoticeFact.paged?(event.payload)
      end)

    with {:ok, paged_ids} <- paged_visibility(paged),
         {:ok, ids} <- current_batch(simple, scopes, viewer) do
      {:ok, MapSet.union(ids, paged_ids)}
    end
  end

  defp paged_visibility(sources) do
    Enum.reduce_while(sources, {:ok, MapSet.new()}, fn {id, event}, {:ok, acc} ->
      case current(event.payload, event.meta) do
        {:ok, :confirmed} -> {:cont, {:ok, MapSet.put(acc, id)}}
        {:ok, :withdrawn} -> {:cont, {:ok, acc}}
        error -> {:halt, error}
      end
    end)
  end

  defp current_batch([], _, _), do: {:ok, MapSet.new()}

  defp current_batch(sources, scopes, viewer) do
    events = Enum.map(sources, &elem(&1, 1))
    refs = Enum.map(events, & &1.payload.activity_ref)
    operations = Enum.map(events, & &1.meta.operation_ref)
    tickets = Enum.map(events, & &1.payload.ticket_ref)

    updates =
      for event <- events,
          event.payload.action == "ticket_update",
          do: event.payload.occurrence_ref

    logs =
      Repo.all(from(l in TicketLog, where: l.event_ref in ^refs))
      |> Map.new(&{&1.event_ref, &1})

    receipts =
      Repo.all(from(r in CommandReceipt, where: r.operation_ref in ^operations))
      |> Map.new(&{&1.operation_ref, &1})

    terminals =
      Repo.all(
        from(l in TicketLog,
          where: l.article_id in ^tickets and l.action == :moved_to_draft,
          group_by: l.article_id,
          select: {l.article_id, max(l.record_sequence)}
        )
      )
      |> Map.new()

    update_proof = update_proofs(updates)

    checked =
      Enum.reduce_while(sources, {:ok, []}, fn {id, event}, {:ok, acc} ->
        data = event.payload

        with {:ok, original_roles} <- NoticeFact.audience_for_verified_event(event),
             {:ok, state} <-
               verify_evidence(
                 data,
                 event.meta,
                 logs[data.activity_ref],
                 receipts[event.meta.operation_ref],
                 update_proof
               ) do
          active = state == :current and Map.get(terminals, data.ticket_ref, 0) <= data.sequence

          {:cont,
           {:ok,
            if(active,
              do: [{id, Map.put(data, :original_roles, original_roles)} | acc],
              else: acc
            )}}
        else
          _ -> {:halt, {:error, :invalid_ticket_notice}}
        end
      end)

    with {:ok, active} <- checked do
      if viewer.interaction_detached_at do
        {:ok, MapSet.new()}
      else
        active
        |> Enum.group_by(fn {_, data} -> elem(Map.fetch!(scopes, data.scope_ref), 1) end)
        |> Enum.reduce_while({:ok, MapSet.new()}, fn {community, group}, {:ok, acc} ->
          case visible_group(group, community, viewer) do
            {:ok, ids} -> {:cont, {:ok, MapSet.union(acc, ids)}}
            error -> {:halt, error}
          end
        end)
      end
    end
  end

  defp update_proofs([]), do: {%{}, MapSet.new()}

  defp update_proofs(ids) do
    rows = Repo.all(from(u in TicketUpdate, where: u.id in ^ids or u.supersedes_id in ^ids))
    {Map.new(rows, &{&1.id, &1}), MapSet.new(rows, & &1.supersedes_id)}
  end

  defp visible_group(group, community, viewer) do
    tickets = Enum.map(group, fn {_, data} -> data.ticket_ref end)

    with {:ok, scopes} <- ticket_scopes(tickets, community, viewer),
         {:ok, roles} <- roles_by_ticket(tickets, community, viewer) do
      ids =
        for {id, data} <- group,
            match?(
              %BindingInstance{id: scope} when scope == data.scope_ref,
              scopes[data.ticket_ref]
            ),
            original_role?(data, Map.get(roles, data.ticket_ref, %{}), data.original_roles),
            into: MapSet.new(),
            do: id

      {:ok, ids}
    end
  end

  defp original_role?(data, roles, original) do
    live = MapSet.new(Map.get(roles, data.recipient_id, []))
    Enum.any?(original, &MapSet.member?(live, &1))
  end

  @doc "仅使用原收件人和原绑定，禁止按后来加入的角色补发。"
  def current(data, meta) do
    with {:ok, original} <- NoticeFact.audience(data, meta) do
      revalidate(data, meta, original)
    end
  end

  @doc "消费事务按原来源声明的全部文章加锁后重验。"
  def current_in_transaction(data, meta) do
    with {:ok, original} <- NoticeFact.audience(data, meta),
         %BindingInstance{} = scope <- Repo.get(BindingInstance, data.scope_ref),
         ids = [data.ticket_ref | Enum.map(original, &hd/1)],
         {:ok, :pass} <- MutationLock.admit(ids, [scope.community_id], :exclusive) do
      revalidate(data, meta, original)
    else
      nil -> {:error, :invalid_ticket_notice}
      {:error, _} = error -> error
    end
  end

  defp revalidate(data, meta, original) do
    with {:ok, state} <- verify(data, meta),
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <-
           instance.article_id == data.ticket_ref and
             instance.community_ref == data.community_ref,
         %User{} = viewer <- Repo.get(User, data.recipient_id),
         %Community{} = community <- Repo.get(Community, instance.community_id),
         {:ok, scope} <- ticket_scope(data.ticket_ref, community, viewer),
         {:ok, roles} <- roles(data.ticket_ref, community, viewer) do
      if state == :current and is_nil(viewer.interaction_detached_at) and scope == instance and
           original_role?(data, roles, original) do
        {:ok, :confirmed}
      else
        {:ok, :withdrawn}
      end
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_ticket_notice}
    end
  end
end
