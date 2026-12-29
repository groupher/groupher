defmodule GroupherServer.CMS.Articles.FirstMention do
  @moduledoc """
  Post 首次公开冻结 P1 和直接提及的原偏好。

      首次公开 -> P1 与提及回执 -> 当前唯一交付方 -> 本人站内列表
  """

  use GroupherServer.EventHub, key: :article_first_mention
  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Messaging, Repo}
  alias CMS.Articles.{MentionOutbox, MutationLock, PostInboxAccess, PostPublications}
  alias CMS.Model.PostPublication
  alias EventHub.Meta

  @identity [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  event(:article_first_mention_delivery,
    required: [:origin_ref, :recipient_id, :change_ref],
    identity: [:origin_ref, :recipient_id, :change_ref],
    compare: [],
    validator: :valid_recipient?,
    require_suboperation: true
  )

  event(:article_first_mention_suspended,
    required: [:origin_ref, :recipient_id],
    identity: [:origin_ref, :recipient_id],
    compare: [],
    validator: :valid_suspension?,
    require_suboperation: true
  )

  listen([:article_first_mention_delivery])

  @doc false
  def source_contract, do: %{__event_hub__() | listener: nil}

  @doc false
  def valid_suspension?(%{origin_ref: ref, recipient_id: id}) do
    Ecto.UUID.cast(ref) == {:ok, ref} and is_integer(id) and id > 0
  end

  @doc false
  def valid_recipient?(%{origin_ref: ref, recipient_id: id, change_ref: change}) do
    Ecto.UUID.cast(ref) == {:ok, ref} and Ecto.UUID.cast(change) == {:ok, change} and
      is_integer(id) and id > 0
  end

  @doc "只在 Post 原公开事务内登记直接提及。"
  def capture(binding, operation) do
    with {:ok, fact} <- PostPublications.record_visible_in_transaction(binding, operation, %{}) do
      case fact do
        :unavailable -> PostPublications.defer_review_in_transaction(binding, operation)
        %PostPublication{} -> register(fact)
      end
    end
  end

  @doc "审核解除后只认领已登记的首发等待。"
  def release_review(article, operation) do
    case PostPublications.release_review_in_transaction(article, operation, %{}) do
      {:ok, %PostPublication{} = fact} -> register(fact)
      result -> result
    end
  end

  @doc "按原 R 复核默认 P1，不重建来源。"
  def revoked(_selection, []), do: {:ok, :unchanged}

  def revoked(%{selection_key: {:post, article, _, _}, operation_ref: operation}, instances) do
    from(r in CMS.Model.Mentions.Receipt,
      where: r.source_ref == ^article and r.instance_id in ^instances and not is_nil(r.revoked_at)
    )
    |> recheck(operation)
  end

  def revoked(_, _), do: {:ok, :unchanged}

  @doc "原连续绑定关闭后唤醒已投递的默认 P1。"
  def closed([], _), do: {:ok, :unchanged}

  def closed(instances, operation) do
    scopes = Enum.map(instances, & &1.id)

    from(r in CMS.Model.Mentions.Receipt, where: r.scope_ref in ^scopes)
    |> recheck(operation)
  end

  defp recheck(query, operation) do
    query =
      from(r in query,
        where:
          r.occurrence_type == :publication and r.source_type == :post and
            r.scope_type == :binding,
        distinct: true,
        select: {r.occurrence_ref, r.recipient_id}
      )

    recipients = Repo.all(query)
    by_origin = Enum.group_by(recipients, fn {ref, _} -> Jason.encode!([ref]) end)
    keys = Map.keys(by_origin)

    origins =
      Repo.all(
        from(e in EventHub.Model.Event,
          where: e.type == "post_first_visible" and e.business_key in ^keys
        )
      )

    origins
    |> Enum.sort_by(& &1.business_key)
    |> Enum.reduce_while({:ok, :unchanged}, fn stored, result ->
      case stored.expected_routes do
        %{"unused_reason" => "原站内首发事实"} ->
          with {:ok, origin} <- EventHub.verify_source(EventHub.comment_outbox!(), stored),
               {:ok, _} <- schedule_recheck(origin, by_origin[stored.business_key], operation) do
            {:cont, {:ok, :recorded}}
          else
            {:error, _} = error -> {:halt, error}
          end

        _ ->
          {:cont, result}
      end
    end)
  end

  defp schedule_recheck(origin, recipients, operation) do
    recipients
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.reduce_while({:ok, :unchanged}, fn {_, recipient}, _ ->
      case schedule(origin, recipient, operation) do
        {:ok, _} -> {:cont, {:ok, :recorded}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp register(fact) do
    scope = %{
      binding_id: fact.physical_binding_id,
      instance_id: fact.scope_ref,
      community_id: fact.community_id
    }

    key = {:post, fact.target_ref, scope, fact.selection_ref}

    occurrence =
      Map.merge(Map.from_struct(fact), %{
        target_type: :post,
        scope_type: :binding,
        occurrence_type: :publication
      })

    with {:ok, receipts} <- CMS.Mentions.attach_occurrence_in_transaction(key, occurrence),
         {:ok, _} <- Messaging.capture_direct_mention_proofs_in_transaction(fact, receipts),
         {:ok, origin} <- persist(:post_first_visible, Map.take(fact, @identity), meta(fact)) do
      receipts
      |> Enum.map(& &1.recipient_id)
      |> Enum.uniq()
      |> Enum.reject(&(&1 == fact.author_id))
      |> Enum.sort()
      |> Enum.reduce_while({:ok, :recorded}, fn recipient, _ ->
        case schedule(origin, recipient, origin.meta.operation_ref) do
          {:ok, _} -> {:cont, {:ok, :recorded}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp schedule(origin, recipient, operation) do
    meta = %Meta{
      operation_ref: operation,
      suboperation_ref: Integer.to_string(recipient),
      causation_id: origin.id,
      occurred_at: origin.meta.occurred_at
    }

    data = %{origin_ref: origin.id, recipient_id: recipient, change_ref: operation}

    case EventHub.live_registry(:direct_mentions) do
      {:ok, registry} ->
        EventHub.persist(registry, :article_first_mention_delivery, 1, data, meta)

      {:error, :event_hub_disabled} ->
        with {:ok, event} <- persist(:article_first_mention_delivery, data, meta),
             {:ok, _} <- MentionOutbox.enqueue(event, :article_first_mention_delivery) do
          {:ok, event}
        end

      {:error, _} = error ->
        error
    end
  end

  @impl true
  def handle(event, %{item_key: "main"}) do
    case deliver(event) do
      {:ok, _} -> {:ok, :completed}
      {:error, :invalid_first_mention_source} -> {:error, {:failed, :invalid_source}}
      {:error, _} -> {:error, {:retry, :temporarily_hidden}}
    end
  end

  def handle(_, _), do: {:error, {:failed, :invalid_source}}

  defp persist(type, data, meta) do
    registry = EventHub.comment_outbox!()

    with {:ok, event} <- EventHub.persist(registry, type, 1, data, meta),
         {:ok, _} <- EventHub.settle_source_only(registry, event.id) do
      {:ok, event}
    end
  end

  @doc "领取原 P1 并实时复核原范围和冻结渠道。"
  def deliver(%{
        payload: %{origin_ref: id, recipient_id: recipient, change_ref: operation},
        meta: delivery_meta
      }) do
    with true <-
           delivery_meta.causation_id == id and
             delivery_meta.suboperation_ref == Integer.to_string(recipient),
         %EventHub.Model.Event{type: "post_first_visible"} = stored <-
           Repo.get(EventHub.Model.Event, id),
         {:ok, origin} <- EventHub.verify_source(EventHub.comment_outbox!(), stored),
         true <- delivery_meta.operation_ref == operation,
         %PostPublication{} = fact <- Repo.get(PostPublication, origin.payload.occurrence_ref),
         true <- origin.payload == Map.take(fact, @identity) and origin.meta == meta(fact),
         {:ok, :pass} <- MutationLock.admit([fact.target_ref], [fact.community_id], :exclusive),
         {:ok, state} <- PostPublications.verify([fact.occurrence_ref]),
         %{status: status} <- state[fact.occurrence_ref] do
      consume(origin, fact, recipient, status)
    else
      _ -> {:error, :invalid_first_mention_source}
    end
  end

  defp consume(_, fact, recipient, :terminated) do
    reconcile(fact, recipient, :terminated)
  end

  defp consume(origin, fact, recipient, :public) do
    cond do
      suspended?(origin.id, recipient) -> {:ok, :suspended}
      PostInboxAccess.visible_to?(recipient, fact) -> reconcile(fact, recipient, :public)
      true -> suspend(origin, fact, recipient)
    end
  end

  defp consume(origin, fact, recipient, :unavailable), do: suspend(origin, fact, recipient)
  defp consume(_, _, _, _), do: {:error, :invalid_first_mention_source}

  defp suspended?(origin, recipient) do
    Repo.get_by(EventHub.Model.Event,
      type: "article_first_mention_suspended",
      business_key: Jason.encode!([origin, recipient])
    ) != nil
  end

  defp suspend(origin, fact, recipient) do
    if Messaging.confirmed_default_post_mention?(fact, recipient) do
      {:ok, :history}
    else
      data = %{origin_ref: origin.id, recipient_id: recipient}

      meta = %Meta{
        operation_ref: origin.meta.operation_ref,
        suboperation_ref: Integer.to_string(recipient),
        causation_id: origin.id,
        occurred_at: origin.meta.occurred_at
      }

      case persist(:article_first_mention_suspended, data, meta) do
        {:ok, _} -> {:ok, :suspended}
        {:error, _} = error -> error
      end
    end
  end

  defp reconcile(fact, recipient, status) do
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with {:ok, groups} <- CMS.Mentions.publication_mention_receipts([{fact, recipient}]),
         {:ok, [_ | _] = receipts} <- Map.fetch(groups, key),
         {:ok, evidence} <-
           Messaging.direct_mention_evidence_in_transaction(Enum.map(receipts, &{fact, &1})) do
      evidence =
        if status == :terminated,
          do: Map.new(evidence, fn {id, _} -> {id, :terminated} end),
          else: evidence

      Messaging.reconcile_default_post_mention_in_transaction(fact, recipient, groups, evidence)
    else
      :error -> {:error, :invalid_first_mention_source}
      {:ok, []} -> {:error, :invalid_first_mention_source}
      {:error, _} = error -> error
    end
  end

  defp meta(fact) do
    %Meta{
      operation_ref: fact.operation_ref,
      suboperation_ref: fact.suboperation_ref,
      occurred_at: fact.occurred_at
    }
  end
end
