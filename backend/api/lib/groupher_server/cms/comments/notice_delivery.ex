defmodule GroupherServer.CMS.Comments.NoticeDelivery do
  @moduledoc """
  在原评论和绑定的核验事务内合并直接角色与提及。原范围失效时停止旧发生。

      EventHub -> NoticeDelivery -> Messaging
  """
  use GroupherServer.EventHub, key: :post_comment_notice
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Repo, Subs}
  alias CMS.Articles.{BindingInstances, MutationLock}
  alias CMS.Comments.{DocNoticeWait, NoticeFact, ResourceSubscription}
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Model.{ArticleBinding, BindingInstance, Comment, CommentBody, CommentLifecycle}
  alias CMS.Model.Mentions.{Receipt, Relation}

  listen([:post_comment_noticed, :post_comment_notice_rechecked])

  @impl true
  def work_keys(event), do: [{:target, {:user, [event.payload.recipient_id]}}]

  @impl true
  def handle(
        %EventHub.Event{type: :post_comment_notice_rechecked, payload: data, meta: meta},
        callback
      ) do
    with true <- data.change_ref == meta.operation_ref and data.origin_ref == meta.causation_id,
         {:ok, event} <-
           EventHub.source_event(
             NoticeFact.registry!(),
             data.origin_ref,
             :post_comment_noticed,
             1
           ),
         true <-
           event.payload.comment_id == data.comment_id and
             event.payload.recipient_id == data.recipient_id,
         true <- event.meta.suboperation_ref == meta.suboperation_ref do
      handle(event, callback)
    else
      _ -> {:error, {:failed, :invalid_source}}
    end
  end

  def handle(
        %EventHub.Event{type: :post_comment_noticed, payload: data, meta: meta} = origin,
        callback
      ) do
    with true <- callback.item_key == Jason.encode!([:target, :user, [data.recipient_id]]),
         true <- meta.suboperation_ref == "#{data.scope_ref}:#{data.recipient_id}",
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         true <-
           instance.article_id == data.article_ref and
             instance.community_ref == data.community_ref and
             instance.physical_binding_id == data.physical_binding_id,
         {:ok, _} <- prepare_subscription(data, instance),
         {:ok, :pass} <-
           MutationLock.admit([instance.article_id], [instance.community_id], :exclusive),
         {:ok, result} <- deliver(origin, instance) do
      if result == :doc_mention_waiting, do: {:ok, result}, else: {:ok, :completed}
    else
      {:error, reason}
      when reason in [:unknown_role, :unknown_channel, :temporarily_hidden, :recovery_required] ->
        {:error, {:retry, reason}}

      _ ->
        {:error, {:failed, :invalid_source}}
    end
  end

  defp prepare_subscription(%{source_thread: source}, _) when is_binary(source) do
    {:ok, :outside}
  end

  defp prepare_subscription(_, instance) do
    ResourceSubscription.prepare(instance.article_id, instance.community_id)
  end

  defp subscription_evidence(%{source_thread: source}, _) when is_binary(source) do
    {:ok, %{}}
  end

  defp subscription_evidence(data, meta), do: Subs.resource_evidence_in_transaction(data, meta)

  defp deliver(%{payload: data, meta: meta} = origin, instance) do
    role = if data.role == "reply", do: :reply, else: :comment

    source =
      if data.occurrence_ref == Integer.to_string(data.comment_id) do
        {:comment, data.comment_id, role, data.target_ref, %{}}
      else
        {:edit, data.occurrence_ref, %{}}
      end

    input = %{
      target_ref: data.article_ref,
      recipient_id: data.recipient_id,
      actor_id: data.actor_id,
      scope: {:binding, data.scope_ref},
      occurred_at: meta.occurred_at,
      proof: :confirmed,
      source: source
    }

    with {:ok, state} <- delivery_state(data, meta, instance) do
      case state do
        :closed ->
          Messaging.reconcile_comment_notice_in_transaction(%{input | proof: :withdrawn})

        state when state in [:hidden, :personal_hidden] ->
          case Messaging.reconcile_comment_notice_in_transaction(%{input | proof: :hidden}) do
            {:ok, :unavailable} -> hold(origin, input, state)
            result -> result
          end

        :visible ->
          with {:ok, proof} <- DocNoticeWait.status(origin) do
            deliver_current(proof, input, data, meta, role)
          end
      end
    end
  end

  defp hold(%{payload: %{source_thread: source}} = origin, input, state)
       when is_binary(source) do
    with {:ok, wait} <- DocNoticeWait.defer(origin, state) do
      case wait do
        :expired ->
          Messaging.reconcile_comment_notice_in_transaction(%{input | proof: :withdrawn})

        _ ->
          {:ok, :doc_mention_waiting}
      end
    end
  end

  defp hold(_, _, _), do: {:error, :temporarily_hidden}

  defp deliver_current(:suspended, _, _, _, _), do: {:ok, :doc_mention_waiting}

  defp deliver_current(:expired, input, _, _, _) do
    Messaging.reconcile_comment_notice_in_transaction(%{input | proof: :withdrawn})
  end

  defp deliver_current(_, input, data, meta, role) do
    with {:ok, direct} <- evidence(data, meta, role),
         {:ok, subscriptions} <- subscription_evidence(data, meta) do
      combined = Map.merge(direct, subscriptions)

      Messaging.reconcile_comment_notice_in_transaction(%{
        input
        | source: put_elem(input.source, tuple_size(input.source) - 1, combined)
      })
    end
  end

  @doc "只在原评论来源和绑定已锁定时复核当前可见性。"
  def subscription_state(data, meta, instance), do: state(data, meta, instance)

  @doc "订阅和直接通知使用同一发生。终止时只撤回订阅依据。"
  def reconcile_subscription(fact, match, state, eligibility) do
    opened = fact.opened
    source = {:comment, opened.payload.comment_id, :comment, fact.target_ref, %{}}

    input = %{
      target_ref: fact.target_ref,
      recipient_id: match.recipient_id,
      actor_id: opened.payload.actor_id,
      scope: {:binding, fact.scope_ref},
      occurred_at: fact.occurred_at,
      proof: :confirmed,
      source: source
    }

    cond do
      state == :closed ->
        Messaging.reconcile_comment_notice_in_transaction(%{input | proof: :withdrawn})

      eligibility == :terminated ->
        Messaging.withdraw_isolated_post_subscription_in_transaction(
          input
          |> Map.put(:proof, :subscription_withdrawn)
          |> Map.put(:history_visible, state == :public),
          match.match_ref
        )

      state == :hidden ->
        case Messaging.reconcile_comment_notice_in_transaction(%{input | proof: :hidden}) do
          {:ok, :unavailable} -> {:error, :temporarily_hidden}
          result -> result
        end

      state == :public and eligibility == :eligible ->
        with {:ok, direct} <- ResourceSubscription.direct_source(fact, match.recipient_id),
             {:ok, reasons} <- original_direct(fact, direct, match.recipient_id) do
          evidence = Map.merge(reasons, Subs.resource_proof(match, eligibility))

          Messaging.reconcile_comment_notice_in_transaction(%{
            input
            | source: put_elem(source, 4, evidence)
          })
        end

      true ->
        {:error, :invalid_source}
    end
  end

  defp original_direct(fact, nil, recipient) do
    opened = fact.opened
    comment = Repo.get!(Comment, opened.payload.comment_id)

    with {:ok, role} <- NoticeFact.role(comment),
         true <- role.role_recipient != recipient,
         data = Map.merge(opened.payload, role),
         data =
           Map.merge(data, %{
             recipient_id: recipient,
             private_boundary: fact.private_boundary,
             occurrence_ref: fact.resource_occurrence,
             community_ref: fact.community_ref
           }),
         {:ok, :visible} <- state(data, opened.meta, fact.instance) do
      {:ok, %{}}
    else
      _ -> {:error, :resource_unverified}
    end
  end

  defp original_direct(fact, direct, recipient) do
    with true <- direct.payload.recipient_id == recipient,
         {:ok, :visible} <- delivery_state(direct.payload, direct.meta, fact.instance) do
      evidence(direct.payload, direct.meta, :comment)
    else
      _ -> {:error, :resource_unverified}
    end
  end

  defp delivery_state(%{private_member_id: id, private_boundary: boundary} = data, meta, instance) do
    case CMS.Communities.PrivateMembers.verify(
           instance.community_id,
           data.recipient_id,
           boundary,
           id
         ) do
      {:ok, :eligible} -> state(data, meta, instance)
      {:error, _} -> {:ok, :closed}
    end
  end

  defp delivery_state(data, meta, instance), do: state(data, meta, instance)

  defp state(data, meta, instance) do
    comment = Repo.get(Comment, data.comment_id)
    ids = if data.role == "reply", do: [data.comment_id, data.target_ref], else: [data.comment_id]

    states =
      Repo.all(from(l in CommentLifecycle, where: l.comment_id in ^ids, select: l.state))

    cond do
      instance.closed_at || Enum.any?(states, &(&1 in [:deleted, :destroy])) ->
        {:ok, :closed}

      is_nil(comment) or length(states) != length(ids) ->
        {:error, :invalid_source}

      Enum.all?(states, &(&1 == :visible)) ->
        verify_live(data, meta, instance, comment, ids)

      true ->
        {:ok, :hidden}
    end
  end

  defp verify_live(data, meta, instance, comment, ids) do
    with true <-
           comment.thread == NoticeFact.source_thread(data) and
             comment.article_id == data.article_ref and
             comment.author_id == data.actor_id and
             DateTime.compare(comment.inserted_at, meta.occurred_at) != :gt,
         true <- origin_valid?(data, meta),
         {:ok, role} <- verify_role(comment),
         true <- role == Map.take(data, [:role, :target_ref, :role_recipient]),
         %CommentBody{} = body <- Repo.get_by(CommentBody, comment_id: comment.id),
         true <-
           body.version >= data.selection_ref and
             (body.version > data.selection_ref or body.body_hash == data.body_hash),
         %ArticleBinding{} = binding <- Repo.get(ArticleBinding, instance.physical_binding_id),
         {:ok, [%BindingInstance{id: id}]} <-
           BindingInstances.resolve_active_scopes_in_transaction([binding]),
         true <- id == instance.id,
         %Accounts.Model.User{} = recipient <- Repo.get(Accounts.Model.User, data.recipient_id),
         %CMS.Model.Community{} = community <-
           Repo.get(CMS.Model.Community, instance.community_id) do
      query =
        Comment
        |> CMS.Gate.scope(
          recipient,
          :read,
          CommentContext.for_thread(comment.thread, community_id: instance.community_id)
        )

      viewer =
        if is_integer(data[:private_boundary]) do
          Repo.get!(Accounts.Model.User, community.user_id)
        end

      public =
        CMS.Gate.scope(
          Comment,
          viewer,
          :read,
          CommentContext.for_thread(comment.thread, community_id: instance.community_id)
        )

      public =
        if viewer do
          from(c in public,
            where:
              not exists(
                from(b in CMS.Model.CommentReviewBlock,
                  where:
                    b.comment_id == parent_as(:gate_comment_lifecycle).comment_id and
                      is_nil(b.resolved_at)
                )
              )
          )
        else
          public
        end

      visible =
        Repo.all(
          from(c in query,
            where: c.id in ^ids and c.id in subquery(from(p in public, select: p.id)),
            select: c.id
          )
        )

      enabled =
        CMS.Communities.Enable.allow_thread(Repo.preload(community, :dashboard), comment.thread)

      cond do
        enabled == {:ok, comment.thread} and Enum.sort(visible) == Enum.sort(ids) ->
          {:ok, :visible}

        is_binary(data[:source_thread]) and enabled == {:ok, comment.thread} ->
          public_ids = Repo.all(from(c in public, where: c.id in ^ids, select: c.id))
          {:ok, if(Enum.sort(public_ids) == Enum.sort(ids), do: :personal_hidden, else: :hidden)}

        true ->
          {:ok, :hidden}
      end
    else
      {:error, :unknown_role} = error -> error
      _ -> {:error, :invalid_source}
    end
  end

  defp verify_role(comment) do
    case NoticeFact.role(comment) do
      {:error, :unverified_comment_source} -> {:error, :unknown_role}
      result -> result
    end
  end

  defp origin_valid?(data, meta) do
    case Repo.get_by(EventHub.Model.Event,
           type: "post_comment_opened",
           business_key: Jason.encode!([data.comment_id])
         ) do
      nil ->
        false

      marker ->
        marker.payload["source_thread"] == data[:source_thread] and
          marker.payload["scope_ref"] == data.scope_ref and
          marker.payload["article_ref"] == data.article_ref and
          marker.payload["actor_id"] == data.actor_id and
          marker.payload["physical_binding_id"] == data.physical_binding_id and
          valid_occurrence?(data, meta, marker)
    end
  end

  defp valid_occurrence?(data, meta, marker) do
    if occurrence_type(data) == :comment do
      marker.operation_ref == meta.operation_ref and marker.occurred_at == meta.occurred_at and
        marker.payload["selection_ref"] == data.selection_ref and
        marker.payload["body_hash"] == data.body_hash
    else
      marker.payload["selection_ref"] < data.selection_ref and
        DateTime.compare(marker.occurred_at, meta.occurred_at) != :gt
    end
  end

  defp evidence(data, meta, role) do
    direct =
      if NoticeFact.source_thread(data) == :post and data.role_recipient == data.recipient_id and
           data.occurrence_ref == Integer.to_string(data.comment_id) do
        [{role, "comment:#{data.comment_id}"}]
      else
        []
      end

    with {:ok, mentions} <- mention(data, meta),
         {:ok, channel} <- Messaging.comment_channel_in_transaction(data) do
      Enum.reduce_while(direct ++ mentions, {:ok, %{}}, fn key, {:ok, acc} ->
        source = {:comment, data.occurrence_ref, data.scope_ref}

        with {:ok, proof} <- channel(data, key, channel),
             {:ok, email} <-
               Messaging.email_source_channel_in_transaction(data.recipient_id, source) do
          proof = if proof.revoked, do: proof, else: %{proof | email: email}
          {:cont, {:ok, Map.put(acc, key, proof)}}
        else
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp mention(%{relation_ref: ref} = data, meta) do
    with %Receipt{} = receipt <-
           Repo.get_by(Receipt, instance_id: ref, scope_type: :binding, scope_ref: data.scope_ref),
         true <-
           receipt.recipient_id == data.recipient_id and receipt.source_type == :comment and
             receipt.source_ref == Integer.to_string(data.comment_id) and
             receipt.occurrence_type == occurrence_type(data) and
             receipt.occurrence_ref == data.occurrence_ref and
             receipt.selection_ref == Integer.to_string(data.selection_ref) and
             receipt.occurred_at == meta.occurred_at,
         true <-
           not is_nil(receipt.revoked_at) or not is_nil(receipt.withdrawn_at) or
             live_relation?(data, ref) do
      {:ok, [{:mention, ref}]}
    else
      _ -> {:error, :invalid_source}
    end
  end

  defp mention(_, _), do: {:ok, []}

  defp live_relation?(data, ref) do
    Repo.exists?(
      from(r in Relation,
        join: b in CommentBody,
        on: b.comment_id == r.source_comment_id and b.version == r.comment_version,
        where:
          r.id == ^ref and r.source_binding_ref == ^data.scope_ref and
            r.source_comment_id == ^data.comment_id and r.target_user_id == ^data.recipient_id and
            r.reference_type == :inline_mention
      )
    )
  end

  defp occurrence_type(data) do
    if data.occurrence_ref == Integer.to_string(data.comment_id), do: :comment, else: :edit
  end

  defp channel(data, {:mention, ref}, channel) do
    receipt =
      Repo.get_by!(Receipt, instance_id: ref, scope_type: :binding, scope_ref: data.scope_ref)

    if receipt.revoked_at || receipt.withdrawn_at do
      authorized(:withdrawn)
    else
      authorized(channel)
    end
  end

  defp channel(_, _, channel), do: authorized(channel)

  defp authorized(:pending), do: {:error, :unknown_channel}

  # 渠道关闭只取消新增资格，已确认依据按当前权限保留。
  defp authorized(:terminated) do
    {:ok, %{role: :proven, authorized: true, revoked: false, inbox: nil, email: nil}}
  end

  defp authorized(:withdrawn) do
    {:ok, %{role: :proven, authorized: false, revoked: true, inbox: nil, email: nil}}
  end

  defp authorized({:enabled, inbox}) do
    {:ok, %{role: :proven, authorized: true, revoked: false, inbox: inbox, email: nil}}
  end
end
