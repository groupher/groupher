defmodule GroupherServer.CMS.Interactions.Consumers.Effects do
  @moduledoc """
  按角色批量领取互动副作用，逻辑效果、邮箱投影和实际待办确认原子提交。
  失败批次拆分隔离，邮箱缓存提交后失效。

      Ticket / Achievement / Notification Todo -> owning effect -> confirmation
  """

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, ErrorCat, Messaging, Repo}
  alias Accounts.Model.User
  alias CMS.{Gate, Model.Article, Model.Comment}
  alias CMS.Interactions.{InboxAccess, InboxOrigin}
  alias CMS.Interactions.Model.{CollectCredit, InteractionEvent}
  alias CMS.Outbox.{InteractionQueue, InteractionWork}

  @doc "运行有界副作用批次，坏目标不阻断其他效果。"
  def run(role) when role in [:ticket, :achievement, :notification] do
    consumer = Atom.to_string(role)
    batch_size = if role == :ticket, do: 500, else: 200
    group_batch_size = if role == :notification, do: 16, else: 8

    with {:ok, claims} <- take(role, consumer, batch_size) do
      work = group(role, claims)

      {:ok,
       work |> Enum.chunk_every(group_batch_size) |> Enum.flat_map(&consume_groups(role, &1))}
    end
  end

  defp take(:notification, consumer, batch_size) do
    case InboxOrigin.mode() do
      {:ok, :live} ->
        InteractionWork.take(:todo, consumer, 500, batch_size)

      {:ok, _} ->
        with {:ok, _} <- InteractionQueue.recover(consumer) do
          InteractionQueue.claim(consumer, batch_size)
        end

      {:error, _} = error ->
        error
    end
  end

  defp take(_role, consumer, batch_size) do
    InteractionWork.take(:todo, consumer, 500, batch_size)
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
        %InteractionEvent{type: :collect, fact_ref: fact_ref} -> {:collect, fact_ref}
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
        %InteractionEvent{type: :collect} = event ->
          {:collect, event.article_ref, event.identity_ref, event.author_user_ref}

        %InteractionEvent{type: :upvote, action: :add} = event ->
          {:upvote, event.target_type, event.stable_target_ref, event.author_user_ref,
           event.binding_ref, event.community_ref}

        _ ->
          {:individual, claim.id}
      end
    end)
    |> Map.values()
  end

  # Bound the transaction by logical effect groups. Lock identities and claims
  # in the same order as single-group delivery, then confirm exact groups once.
  defp consume_groups(role, [group]), do: [consume(role, group)]

  defp consume_groups(role, groups) do
    claims = List.flatten(groups)

    result =
      try do
        Repo.transact_result(fn ->
          lock_effect_identities(claims, role)

          with {:ok, current} <- InteractionQueue.lock_batch(claims),
               {:ok, outcomes} <- deliver_groups(role, groups, current),
               {:ok, {outcomes, users}} <- sync_mailboxes(role, outcomes),
               {:ok, _} <- confirm_groups(role, current, outcomes) do
            {:ok, {Enum.reverse(outcomes) |> Enum.map(&elem(&1, 1)), users}}
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_effect_sql_failure}
      end

    case result do
      {:ok, {outcomes, users}} ->
        invalidate_mailboxes(users)
        outcomes

      {:error, _reason} ->
        {left, right} = Enum.split(groups, div(length(groups), 2))
        consume_groups(role, left) ++ consume_groups(role, right)
    end
  end

  defp deliver_groups(role, groups, current) do
    by_id = Map.new(current, &{&1.id, &1})
    ids = Enum.map(current, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
      )

    if length(events) == length(current) do
      sources = Map.new(events, &{&1.id, &1})

      Enum.reduce_while(groups, {:ok, []}, fn group, {:ok, outcomes} ->
        locked = group |> Enum.map(&Map.fetch!(by_id, &1.id)) |> Enum.sort_by(& &1.id)
        inputs = Enum.map(locked, &Map.fetch!(sources, &1.event_id))

        case deliver_event_group(role, inputs) do
          {:ok, outcome} -> {:cont, {:ok, [{locked, outcome} | outcomes]}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      {:error, :interaction_effect_source_missing}
    end
  end

  defp sync_mailboxes(:notification, outcomes) do
    recipients = Enum.flat_map(outcomes, fn {_claims, delivery} -> delivery.user_ids end)

    with {:ok, users} <- sync_recipients(recipients) do
      normalized = Enum.map(outcomes, fn {claims, delivery} -> {claims, delivery.result} end)
      {:ok, {normalized, users}}
    end
  end

  defp sync_mailboxes(_role, outcomes), do: {:ok, {outcomes, []}}

  defp sync_recipients([]), do: {:ok, []}

  defp sync_recipients(recipients) do
    Accounts.mailbox_update_status_many_in_transaction(recipients)
  end

  defp invalidate_mailboxes([]), do: {:ok, :pass}
  defp invalidate_mailboxes(users), do: Accounts.mailbox_invalidate_users(users)

  defp confirm_groups(role, current, outcomes) do
    {terminated, delivered} =
      Enum.split_with(outcomes, fn {_claims, outcome} -> outcome == :terminated end)

    complete(
      role,
      current,
      Enum.flat_map(delivered, &elem(&1, 0)),
      Enum.flat_map(terminated, &elem(&1, 0))
    )
  end

  defp complete(:notification, current, delivered, terminated) do
    case InboxOrigin.mode() do
      {:ok, :live} ->
        InteractionWork.complete_locked(current, delivered, terminated)

      {:ok, _} ->
        with {:ok, count} <- InteractionQueue.confirm_batch(terminated, :terminated),
             {:ok, delivered_count} <- InteractionQueue.confirm_batch(delivered, :done) do
          {:ok, count + delivered_count}
        end

      {:error, _} = error ->
        error
    end
  end

  defp complete(_role, current, delivered, terminated) do
    InteractionWork.complete_locked(current, delivered, terminated)
  end

  defp consume(role, claims) do
    result =
      try do
        Repo.transact_result(fn ->
          lock_effect_identities(claims, role)

          with {:ok, current} <- InteractionQueue.lock_batch(claims),
               {:ok, outcome} <- deliver_claims(role, current),
               {:ok, {[{^current, outcome}], users}} <- sync_mailboxes(role, [{current, outcome}]),
               {:ok, _} <- confirm_groups(role, current, [{current, outcome}]) do
            {:ok, {outcome, users}}
          end
        end)
      rescue
        _error in [Postgrex.Error, DBConnection.ConnectionError] ->
          {:error, :interaction_effect_sql_failure}
      end

    case result do
      {:ok, {outcome, users}} ->
        invalidate_mailboxes(users)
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
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
      )

    if length(events) == length(claims) do
      CMS.Tickets.InteractionIntents.source_changes(events)
    else
      {:error, :interaction_ticket_source_missing}
    end
  end

  defp deliver_claims(role, claims) when length(claims) > 1 do
    ids = Enum.map(claims, & &1.event_id)

    events =
      Repo.all(
        from(e in InteractionEvent, where: e.id in ^ids, order_by: e.id, lock: "FOR SHARE")
      )

    if length(events) == length(claims) do
      sources = Map.new(events, &{&1.id, &1})
      deliver_event_group(role, Enum.map(claims, &Map.fetch!(sources, &1.event_id)))
    else
      {:error, :interaction_effect_source_missing}
    end
  end

  defp deliver_claims(role, claims) do
    with {:ok, event} <- source(hd(claims)), do: deliver_event_group(role, [event])
  end

  defp deliver_event_group(:achievement, [%InteractionEvent{type: :collect} = event | _] = events) do
    if Enum.all?(events, &(&1.type == :collect and &1.fact_ref == event.fact_ref)) do
      removed = Enum.find(events, &(&1.action == :remove))
      collect_credit(removed || event)
    else
      {:error, :interaction_achievement_group_mismatch}
    end
  end

  defp deliver_event_group(:achievement, events) when length(events) > 1 do
    deliver_upvote_achievements(events)
  end

  # 旧任务只确认终局，不再用表情冒充点赞。
  defp deliver_event_group(:notification, [%InteractionEvent{type: :emotion}]) do
    notice_result(:terminated)
  end

  defp deliver_event_group(:notification, [%InteractionEvent{type: type} | _] = events)
       when type in [:upvote, :collect] do
    case InboxOrigin.mode() do
      {:ok, :legacy} -> deliver_notification_group(events)
      {:ok, _} -> InboxAccess.deliver(events)
      {:error, _} = error -> error
    end
  end

  defp deliver_event_group(role, [event | _]), do: deliver(role, event)

  defp deliver_notification_group([%InteractionEvent{type: :collect} = event | _] = events) do
    identity = Map.take(event, [:type, :article_ref, :identity_ref, :author_user_ref])

    if Enum.all?(events, &(Map.take(&1, Map.keys(identity)) == identity)) do
      deliver_collect_notifications(events)
    else
      {:error, :interaction_notification_group_mismatch}
    end
  end

  defp deliver_notification_group([%InteractionEvent{type: :upvote} = event | _] = events) do
    fields = [
      :type,
      :action,
      :target_type,
      :stable_target_ref,
      :article_ref,
      :author_user_ref,
      :binding_ref,
      :community_ref
    ]

    identity = Map.take(event, fields)

    if Enum.all?(events, &(Map.take(&1, fields) == identity)) do
      representatives =
        events
        |> Enum.reject(&is_nil(&1.identity_ref))
        |> Enum.uniq_by(& &1.identity_ref)

      case representatives do
        [] -> notice_result(:terminated)
        [single] -> deliver(:notification, single)
        group -> deliver_upvote_notification_group(group)
      end
    else
      {:error, :interaction_notification_group_mismatch}
    end
  end

  defp deliver_upvote_achievements(events) do
    if Enum.all?(events, &(&1.type == :upvote and &1.action == :add)) do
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

  defp source(claim) do
    case Repo.one(from(e in InteractionEvent, where: e.id == ^claim.event_id, lock: "FOR SHARE")) do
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

  defp deliver(:notification, %InteractionEvent{type: :collect} = event) do
    deliver_collect_notifications([event])
  end

  defp deliver(
         :notification,
         %InteractionEvent{type: :upvote, action: :add, target_type: :article} = event
       ) do
    with {:ok, context} <- notification_context(event), do: notify(context, event)
  end

  defp deliver(
         :notification,
         %InteractionEvent{type: :upvote, action: :add, target_type: :comment} = event
       ) do
    with {:ok, {article, actor}} <- notification_context(event),
         %Comment{} = comment <-
           Repo.one(
             from(c in Comment,
               join: l in CMS.Model.CommentLifecycle,
               on: l.comment_id == c.id,
               where: c.id == ^String.to_integer(event.stable_target_ref) and l.state == :visible
             )
           ) do
      comment_notice(event, article, comment, actor)
    else
      {:ok, :unavailable} -> notice_result(:terminated)
      nil -> notice_result(:terminated)
      {:error, _} = error -> error
    end
  end

  defp deliver(:notification, _event), do: notice_result(:terminated)

  defp deliver_collect_notifications([event | _] = events)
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

      case collected do
        nil ->
          Messaging.revoke_notice_in_transaction(attrs, actor)

        fact ->
          current =
            Enum.find(
              events,
              &(&1.action == :add and &1.fact_ref == "article_collect/#{fact.id}")
            )

          if current do
            case Repo.get(CMS.Model.ArticlePublic, article.id) do
              nil ->
                notice_result(:terminated)

              public ->
                notice = %{attrs | delivery_key: "interaction:#{current.id}:notification"}

                Messaging.record_notice_in_transaction(
                  Map.put(notice, :title, public.title),
                  actor
                )
            end
          else
            notice_result(:pass)
          end
      end
    else
      _ -> notice_result(:terminated)
    end
  end

  defp deliver_collect_notifications(_events), do: notice_result(:terminated)

  @doc """
  身份维护删除收藏事实时撤销净奖励，并阻止迟到新增奖励复活。

  ## Examples

      Effects.retire_collect_credits([fact.id])
  """
  def retire_collect_credits(fact_ids) when is_list(fact_ids) do
    refs = Enum.map(fact_ids, &"article_collect/#{&1}")

    recipients =
      Repo.all(
        from(c in CollectCredit,
          where: c.fact_ref in ^refs and c.credited and not c.removed,
          where: not is_nil(c.beneficiary_user_ref),
          select: c.beneficiary_user_ref,
          distinct: true,
          order_by: c.beneficiary_user_ref
        )
      )

    locked =
      Repo.all(
        from(u in User,
          where: u.id in ^recipients,
          order_by: u.id,
          select: u.id,
          lock: "FOR NO KEY UPDATE SKIP LOCKED"
        )
      )

    if locked == recipients do
      now = DateTime.utc_now(:second)

      Repo.insert_all(
        CollectCredit,
        Enum.map(refs, &%{fact_ref: &1, removed: true, inserted_at: now, updated_at: now}),
        on_conflict: :nothing
      )

      credits =
        Repo.all(
          from(c in CollectCredit,
            where: c.fact_ref in ^refs,
            order_by: c.fact_ref,
            lock: "FOR UPDATE"
          )
        )

      Enum.reduce_while(credits, {:ok, :retired}, fn credit, _ ->
        case apply_collect_credit(credit, :remove) do
          {:ok, _} -> {:cont, {:ok, :retired}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      {:error, :interaction_identity_cleanup_busy}
    end
  end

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

  defp apply_collect_credit(credit, :remove) do
    Repo.update(Ecto.Changeset.change(credit, removed: true, credited: false))
  end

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

  defp comment_notice(event, article, comment, actor) do
    Messaging.record_notice_in_transaction(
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
              is_nil(event.binding_ref) or is_nil(event.community_ref) do
    {:ok, :unavailable}
  end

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

  defp deliver_upvote_notification_group([event | _] = events) do
    with {:ok, {article, first_actor}} <- notification_context(event),
         {:ok, actors} <- group_actors(events, first_actor),
         {:ok, {attrs, deliveries}} <- group_upvote_notice(event, article, actors),
         {:ok, delivery} <- Messaging.record_notice_group_in_transaction(attrs, deliveries) do
      {:ok, %{result: :delivered, user_ids: delivery.user_ids}}
    else
      {:ok, :unavailable} -> {:error, :interaction_notification_group_unavailable}
      {:error, _} = error -> error
    end
  end

  defp group_actors(events, first_actor) do
    remaining_ids = events |> Enum.map(& &1.identity_ref) |> Enum.reject(&(&1 == first_actor.id))

    actors =
      Repo.all(from(u in User, where: u.id in ^remaining_ids))
      |> Map.new(&{&1.id, &1})
      |> Map.put(first_actor.id, first_actor)

    if map_size(actors) == length(events) do
      {:ok, Enum.map(events, &{&1, Map.fetch!(actors, &1.identity_ref)})}
    else
      {:error, :interaction_notification_group_unavailable}
    end
  end

  defp group_upvote_notice(%InteractionEvent{target_type: :article} = event, article, actors) do
    settings = if is_nil(article.community.dashboard), do: nil, else: article.community

    with {:ok, _} <- CMS.Communities.Enable.thread?(settings, article.thread) do
      deliveries =
        Enum.reject(actors, fn {_event, actor} -> actor.id == event.author_user_ref end)

      {:ok, {upvote_notice_attrs(event, article), notice_deliveries(deliveries)}}
    end
  end

  defp group_upvote_notice(%InteractionEvent{target_type: :comment} = event, article, actors) do
    comment_id = String.to_integer(event.stable_target_ref)

    visible =
      Repo.exists?(
        from(c in Comment,
          join: l in CMS.Model.CommentLifecycle,
          on: l.comment_id == c.id,
          where: c.id == ^comment_id and l.state == :visible
        )
      )

    if visible do
      {:ok,
       {Map.put(upvote_notice_attrs(event, article), :comment_id, comment_id),
        notice_deliveries(actors)}}
    else
      {:error, :interaction_notification_group_unavailable}
    end
  end

  defp upvote_notice_attrs(event, article) do
    %{
      type: :upvote,
      thread: article.thread,
      article_id: article.id,
      title: article.title,
      user_id: event.author_user_ref
    }
  end

  defp notice_deliveries(actors) do
    Enum.map(actors, fn {event, actor} ->
      %{delivery_key: "interaction:#{event.id}:notification", actor: actor}
    end)
  end

  defp notice_result(result), do: {:ok, %{result: result, user_ids: []}}

  defp notify(:unavailable, _event), do: notice_result(:terminated)

  defp notify({%Article{author: %{user_id: id}}, %{id: id}}, _event) do
    notice_result(:pass)
  end

  defp notify({post, actor}, event) do
    settings = if is_nil(post.community.dashboard), do: nil, else: post.community

    with {:ok, _} <- CMS.Communities.Enable.thread?(settings, post.thread),
         {:ok, delivery} <-
           Messaging.record_notice_in_transaction(
             %{
               type: :upvote,
               thread: post.thread,
               article_id: post.id,
               title: post.title,
               user_id: event.author_user_ref,
               delivery_key: "interaction:#{event.id}:notification"
             },
             actor
           ) do
      {:ok, %{delivery | result: :delivered}}
    else
      {:error, %ErrorCat.Error{reason: :thread_not_visible}} ->
        notice_result(:terminated)

      {:error, _} = error ->
        error
    end
  end
end
