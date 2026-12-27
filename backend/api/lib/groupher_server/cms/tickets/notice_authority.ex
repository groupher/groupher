defmodule GroupherServer.CMS.Tickets.NoticeAuthority do
  @moduledoc """
  在同一 Ticket 范围核对公开资格及原 Post 身份。角色固定到原来源关系和连续绑定。

      Ticket -> public Gate -> Post author / comment participant
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, Activity, CMS, Repo}
  alias Accounts.Model.User
  alias Activity.Model.TicketLog
  alias CMS.Gate.Context.Scope
  alias CMS.Model.{Article, ArticleBinding, ArticleReviewBlock, Author, BindingInstance}
  alias CMS.Model.{Comment, CommandReceipt, TicketState, TicketUpdate}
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

  @doc "核对受信命令主体、原活动、原公开更新和终止记录。"
  def verify(data, meta) do
    with %TicketLog{} = activity <- Repo.get_by(TicketLog, event_ref: data.activity_ref),
         true <-
           activity.operation_ref == meta.operation_ref and activity.article_id == data.ticket_ref and
             activity.record_sequence == data.sequence and activity.actor_type == :user,
         %CommandReceipt{initiator_type: "user", initiator_key: actor} <-
           Repo.get_by(CommandReceipt, operation_ref: meta.operation_ref),
         true <- actor == Integer.to_string(data.actor_id),
         {:ok, state} <- verify_action(data, meta, activity) do
      if state == :current and not withdrawn?(activity) do
        {:ok, :current}
      else
        {:ok, :terminated}
      end
    else
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  defp verify_action(%{action: "ticket_update"} = data, meta, activity) do
    case Repo.get(TicketUpdate, data.occurrence_ref) do
      %TicketUpdate{visibility: :public} = update ->
        if update.author_id == data.actor_id and update.ticket_id == data.ticket_ref and
             update.published_at == meta.occurred_at and matches_update?(activity, update) do
          if Repo.exists?(from(u in TicketUpdate, where: u.supersedes_id == ^update.id)) do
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

  defp verify_action(data, meta, activity) do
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
    with {:ok, tickets} <-
           CMS.Gate.scope(TicketState, viewer, :read, Scope.Ticket.public(community)) do
      query =
        from([ticket_state: state, ticket_binding: binding] in tickets,
          join: instance in BindingInstance,
          on:
            instance.physical_binding_id == binding.id and instance.article_id == state.article_id and
              instance.community_id == ^community.id and instance.community_ref == ^community.ref and
              is_nil(instance.closed_at),
          where: state.article_id == ^ticket_id,
          where:
            not exists(
              from(b in ArticleReviewBlock,
                where: b.article_id == ^ticket_id and is_nil(b.resolved_at),
                select: 1
              )
            ),
          select: instance
        )

      case Repo.one(query) do
        nil -> {:ok, :unavailable}
        instance -> {:ok, instance}
      end
    end
  end

  @doc "读取可见来源对应的真实作者与评论角色，保留全部独立依据。"
  def roles(ticket, community, viewer) do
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
          where: s.ticket_id == ^ticket and s.type == :post and s.post_id in subquery(public),
          select: %{link: s.id, post: s.post_id, scope: i.id}
        )

      authors =
        from(l in subquery(links),
          join: a in Article,
          on: a.id == l.post,
          join: author in Author,
          on: author.id == a.author_id,
          select: {author.user_id, l.post, l.link, l.scope}
        )

      commenters =
        from([c, gate_comment_lifecycle: lifecycle] in comments,
          join: l in subquery(links),
          on: c.article_id == l.post,
          where: lifecycle.state == :visible,
          select: {c.author_id, l.post, l.link, l.scope, c.id}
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
        |> Enum.map(fn {id, post, link, scope} -> {id, [post, link, scope, "author"]} end)

      commenters =
        Repo.all(commenters)
        |> Enum.map(fn {id, post, link, scope, comment_id} ->
          {id, [post, link, scope, "comment", comment_id]}
        end)

      {:ok, Enum.group_by(authors ++ commenters, &elem(&1, 0), &elem(&1, 1))}
    else
      _ -> {:error, :invalid_ticket_notice}
    end
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    alias CMS.Articles.MutationLock
    alias CMS.Model.Community
    alias CMS.Tickets.NoticeFact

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
        live = MapSet.new(Map.get(roles, data.recipient_id, []))

        if state == :current and is_nil(viewer.interaction_detached_at) and scope == instance and
             Enum.any?(original, &MapSet.member?(live, &1)) do
          {:ok, :confirmed}
        else
          {:ok, :withdrawn}
        end
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid_ticket_notice}
      end
    end
  else
    def current(_, _), do: {:error, :invalid_ticket_notice}
    def current_in_transaction(_, _), do: {:error, :invalid_ticket_notice}
  end
end
