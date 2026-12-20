defmodule GroupherServer.CMS.Interactions.Consumers.Effects do
  @moduledoc """
  按角色批量领取互动副作用；每个领域效果与对应待办确认保持独立事务。

      Ticket / Achievement / Notification Todo -> owning effect -> confirmation
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.{Events, Gate, Model.Article, Model.Comment}
  alias CMS.Interactions.Model.{CollectCredit, InteractionEvent}
  alias CMS.Outbox.InteractionQueue

  @doc "运行有界副作用批次，坏目标不阻断其他效果。"
  def run(role) when role in [:ticket, :achievement, :notification] do
    consumer = Atom.to_string(role)
    batch_size = if role == :ticket, do: 500, else: 100

    with {:ok, _} <- InteractionQueue.recover(consumer),
         {:ok, claims} <- InteractionQueue.claim(consumer, batch_size) do
      work = group(role, claims)
      {:ok, Enum.map(work, &consume(role, &1))}
    end
  end

  defp group(:ticket, []), do: []
  defp group(:ticket, claims), do: [claims]

  defp group(:achievement, claims) do
    ids = Enum.map(claims, & &1.event_id)
    events = Repo.all(from(e in InteractionEvent, where: e.id in ^ids)) |> Map.new(&{&1.id, &1})

    claims
    |> Enum.group_by(fn claim ->
      case Map.get(events, claim.event_id) do
        %InteractionEvent{type: :upvote, author_user_ref: recipient} -> {:upvote, recipient}
        _ -> {:individual, claim.id}
      end
    end)
    |> Map.values()
  end

  defp group(:notification, claims) do
    ids = Enum.map(claims, & &1.event_id)
    events = Repo.all(from(e in InteractionEvent, where: e.id in ^ids)) |> Map.new(&{&1.id, &1})

    claims
    |> Enum.group_by(fn claim ->
      case Map.get(events, claim.event_id) do
        %InteractionEvent{type: type, action: :add} = event when type in [:upvote, :emotion] ->
          {event.target_type, event.stable_target_ref, event.type, event.identity_ref,
           event.author_user_ref, event.binding_ref, event.community_ref}

        _ ->
          {:individual, claim.id}
      end
    end)
    |> Map.values()
  end

  defp consume(role, claims) do
    result =
      try do
        Repo.transact_result(fn ->
          lock_effect_identities(claims, role)

          with {:ok, current} <- InteractionQueue.lock_batch(claims),
               {:ok, outcome} <- deliver_claims(role, current),
               status = if(outcome == :terminated, do: :terminated, else: :done),
               {:ok, _} <- InteractionQueue.confirm_batch(current, status) do
            {:ok, outcome}
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_effect_sql_failure}
      end

    case result do
      {:ok, outcome} ->
        outcome

      {:error, _reason} when length(claims) > 1 ->
        {left, right} = Enum.split(claims, div(length(claims), 2))
        [consume(role, left), consume(role, right)]

      {:error, reason} ->
        Enum.map(claims, &InteractionQueue.fail(&1, reason))
    end
  end

  defp lock_effect_identities(claims, role) do
    ids = Enum.map(claims, & &1.event_id)

    sources = Repo.all(from(e in InteractionEvent, where: e.id in ^ids))
    actors = Enum.flat_map(sources, fn event -> [event.identity_ref, event.author_user_ref] end)

    collect_facts =
      for event <- sources, role == :achievement and event.type == :collect, do: event.fact_ref

    recipients =
      if collect_facts == [],
        do: [],
        else:
          Repo.all(
            from(e in InteractionEvent,
              where: e.fact_ref in ^collect_facts and e.type == :collect and e.action == :add,
              select: e.author_user_ref
            )
          )

    users = Enum.uniq(Enum.reject(actors ++ recipients, &is_nil/1))

    identities = from(u in User, where: u.id in ^users, order_by: u.id, select: u.id)

    if role in [:achievement, :notification] do
      Repo.all(from(u in identities, lock: "FOR NO KEY UPDATE"))
    else
      Repo.all(from(u in identities, lock: "FOR KEY SHARE"))
    end
  end

  defp deliver_claims(:ticket, claims) do
    ids = Enum.map(claims, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR UPDATE")
      )

    if length(events) == length(claims) do
      CMS.Tickets.InteractionIntents.source_changes(events)
    else
      {:error, :interaction_ticket_source_missing}
    end
  end

  defp deliver_claims(:achievement, claims) when length(claims) > 1 do
    ids = Enum.map(claims, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR UPDATE")
      )

    if length(events) == length(claims) and
         Enum.all?(events, &(&1.type == :upvote and &1.action == :add)) do
      recipients =
        events
        |> Enum.reject(&is_nil(&1.author_user_ref))
        |> Enum.frequencies_by(& &1.author_user_ref)

      Enum.reduce_while(
        recipients,
        {:ok, if(map_size(recipients) == 0, do: :terminated, else: :pass)},
        fn {recipient, count}, _ ->
          case Repo.get(User, recipient) do
            nil ->
              {:cont, {:ok, :pass}}

            author ->
              case Accounts.achievements_credit_upvotes_in_transaction(author, count) do
                {:ok, _} = result -> {:cont, result}
                {:error, _} = error -> {:halt, error}
              end
          end
        end
      )
    else
      {:error, :interaction_achievement_group_mismatch}
    end
  end

  defp deliver_claims(role, claims) do
    with {:ok, event} <- source(hd(claims)), do: deliver(role, event)
  end

  defp source(claim) do
    case Repo.one(from(e in InteractionEvent, where: e.id == ^claim.event_id, lock: "FOR UPDATE")) do
      nil -> {:error, :interaction_effect_source_missing}
      event -> {:ok, event}
    end
  end

  defp deliver(:achievement, %InteractionEvent{type: :collect} = event), do: collect_credit(event)

  defp deliver(:achievement, %InteractionEvent{
         type: :upvote,
         action: :add,
         author_user_ref: recipient
       })
       when is_integer(recipient) do
    case Repo.get(User, recipient) do
      nil -> {:ok, :terminated}
      author -> Accounts.achievements_achieve(author, :inc, :upvote)
    end
  end

  defp deliver(:achievement, _event), do: {:ok, :terminated}

  defp deliver(:notification, %InteractionEvent{type: :collect} = event)
       when is_integer(event.identity_ref) and is_integer(event.author_user_ref) do
    with %User{} = actor <- Repo.get(User, event.identity_ref),
         %User{} <- Repo.get(User, event.author_user_ref),
         %Article{} = article <- Repo.get(Article, event.article_ref) do
      attrs = %{
        type: :collect,
        thread: article.thread,
        article_id: article.id,
        user_id: event.author_user_ref,
        delivery_key: "interaction:#{event.id}:notification"
      }

      collected =
        Repo.get_by(CMS.Model.ArticleCollect,
          article_id: event.article_ref,
          user_id: event.identity_ref
        )

      if (event.action == :add and collected) &&
           event.fact_ref == "article_collect/#{collected.id}" do
        case Repo.get(CMS.Model.ArticlePublic, article.id) do
          nil -> {:ok, :terminated}
          public -> Messaging.send_notice(Map.put(attrs, :title, public.title), actor)
        end
      else
        if is_nil(collected), do: Messaging.revoke_notice(attrs, actor), else: {:ok, :pass}
      end
    else
      _ -> {:ok, :terminated}
    end
  end

  defp deliver(:notification, %InteractionEvent{action: :add, target_type: :article} = event) do
    with {:ok, context} <- notification_context(event), do: notify(context, event)
  end

  defp deliver(:notification, %InteractionEvent{action: :add, target_type: :comment} = event) do
    with {:ok, {article, actor}} <- notification_context(event),
         %Comment{} = comment <-
           Repo.one(
             from(c in Comment,
               join: l in CMS.Model.CommentLifecycle,
               on: l.comment_id == c.id,
               where: c.id == ^String.to_integer(event.stable_target_ref) and l.state == :visible
             )
           ),
         {:ok, _} <- comment_notice(event, article, comment, actor) do
      Events.emit(:subscribe_community, %{target: article.community, user: actor})
    else
      {:ok, :unavailable} -> {:ok, :terminated}
      nil -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end

  defp deliver(:notification, _event), do: {:ok, :terminated}

  defp collect_credit(event) do
    recipient =
      Repo.one(
        from(e in InteractionEvent,
          where: e.fact_ref == ^event.fact_ref and e.type == :collect and e.action == :add,
          select: e.author_user_ref
        )
      )

    now = DateTime.utc_now(:second)

    Repo.insert_all(
      CollectCredit,
      [
        %{
          fact_ref: event.fact_ref,
          beneficiary_user_ref: recipient,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing
    )

    credit =
      Repo.one!(
        from(c in CollectCredit, where: c.fact_ref == ^event.fact_ref, lock: "FOR UPDATE")
      )

    apply_collect_credit(credit, event.action)
  end

  defp apply_collect_credit(%CollectCredit{removed: true}, _action), do: {:ok, :pass}

  defp apply_collect_credit(
         %CollectCredit{credited: true, beneficiary_user_ref: recipient} = credit,
         :remove
       )
       when is_integer(recipient) do
    with %User{} = author <- Repo.get(User, recipient),
         {:ok, _} <- Accounts.achievements_achieve(author, :dec, :collect) do
      Repo.update(Ecto.Changeset.change(credit, removed: true, credited: false))
    else
      nil -> Repo.update(Ecto.Changeset.change(credit, removed: true, credited: false))
      {:error, _} = error -> error
    end
  end

  defp apply_collect_credit(credit, :remove),
    do: Repo.update(Ecto.Changeset.change(credit, removed: true))

  defp apply_collect_credit(%CollectCredit{credited: true}, :add), do: {:ok, :pass}

  defp apply_collect_credit(%CollectCredit{beneficiary_user_ref: recipient} = credit, :add)
       when is_integer(recipient) do
    with %User{} = author <- Repo.get(User, recipient),
         {:ok, _} <- Accounts.achievements_achieve(author, :inc, :collect) do
      Repo.update(Ecto.Changeset.change(credit, credited: true))
    else
      nil -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end

  defp apply_collect_credit(_credit, :add), do: {:ok, :terminated}

  defp comment_notice(%InteractionEvent{type: :emotion}, _article, _comment, _actor),
    do: {:ok, :subscribed}

  defp comment_notice(event, article, comment, actor) do
    Messaging.send_notice(
      %{
        type: :upvote,
        thread: article.thread,
        article_id: article.id,
        title: article.title,
        user_id: event.author_user_ref,
        comment_id: comment.id,
        delivery_key: "interaction:#{event.id}:notification"
      },
      actor
    )
  end

  defp notification_context(event)
       when is_nil(event.identity_ref) or is_nil(event.author_user_ref) or
              is_nil(event.binding_ref) or is_nil(event.community_ref),
       do: {:ok, :unavailable}

  defp notification_context(event) do
    thread = String.to_existing_atom(event.article_thread)

    context =
      if thread == :doc,
        do: CMS.Gate.Context.Scope.Doc.public(),
        else: CMS.Gate.Context.Scope.Article.public(thread)

    scope = Gate.scope(Article, nil, :read, context)

    query =
      from(
        [
          article,
          gate_article_binding: binding,
          gate_community: community,
          gate_article_public: head
        ] in scope,
        join: actor in User,
        on: actor.id == ^event.identity_ref,
        join: recipient in User,
        on: recipient.id == ^event.author_user_ref,
        left_join: dashboard in assoc(community, :dashboard),
        where:
          article.id == ^event.article_ref and binding.id == ^event.binding_ref and
            binding.community_id == ^event.community_ref,
        select: {article, community, dashboard, actor, recipient.id, head.title}
      )

    case Repo.one(query) do
      nil ->
        {:ok, :unavailable}

      {article, community, dashboard, actor, recipient, title} ->
        post = %{
          article
          | community: %{community | dashboard: dashboard},
            author: %CMS.Model.Author{user_id: recipient},
            title: title
        }

        {:ok, {post, actor}}
    end
  end

  defp notify(:unavailable, _event), do: {:ok, :terminated}

  defp notify({%Article{author: %{user_id: id}} = post, %{id: id} = actor}, _event) do
    Events.emit(:subscribe_community, %{target: post.community, user: actor})
  end

  defp notify({post, actor}, event) do
    settings = if is_nil(post.community.dashboard), do: nil, else: post.community

    with {:ok, _} <- CMS.Communities.Enable.thread?(settings, post.thread),
         {:ok, _} <-
           Messaging.send_notice(
             %{
               type: :upvote,
               thread: post.thread,
               article_id: post.id,
               title: post.title,
               user_id: event.author_user_ref,
               delivery_key: "interaction:#{event.id}:notification"
             },
             actor
           ),
         {:ok, _} <- Events.emit(:subscribe_community, %{target: post.community, user: actor}) do
      {:ok, :delivered}
    else
      {:error, %GroupherServer.ErrorCat.Error{reason: :thread_not_visible}} -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end
end
