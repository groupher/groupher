defmodule GroupherServer.CMS.Tickets.NoticeDelivery do
  @moduledoc """
  同一原发生和收件人只交付一次。重验只能缩小原名单。

      EventHub -> original scope and audience -> Messaging Single
  """

  use GroupherServer.EventHub, key: :ticket_notice

  listen([:ticket_noticed, :ticket_notice_rechecked])

  @impl true
  def work_keys(event), do: [{:target, {:user, [event.payload.recipient_id]}}]

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias CMS.Tickets.{NoticeAuthority, NoticeFact}

  @impl true
  def handle(
        %EventHub.Event{type: :ticket_notice_rechecked, payload: data, meta: meta},
        callback
      ) do
    with true <- meta.operation_ref == data.change_ref and meta.causation_id == data.origin_ref,
         {:ok, event} <-
           EventHub.source_event(NoticeFact.registry!(), data.origin_ref, :ticket_noticed, 1),
         true <-
           event.payload.recipient_id == data.recipient_id and
             event.meta.suboperation_ref == meta.suboperation_ref do
      handle(event, callback)
    else
      _ -> {:error, {:failed, :invalid_ticket_notice}}
    end
  end

  def handle(%EventHub.Event{type: :ticket_noticed, payload: data, meta: meta}, callback) do
    with true <- callback.item_key == Jason.encode!([:target, :user, [data.recipient_id]]),
         true <- meta.suboperation_ref == "#{data.scope_ref}:#{data.recipient_id}",
         {:ok, proof} <- NoticeAuthority.current_in_transaction(data, meta),
         {:ok, _} <- reconcile(data, meta, data.recipient_id, proof) do
      {:ok, :completed}
    else
      {:error, :invalid_ticket_notice} -> {:error, {:failed, :invalid_ticket_notice}}
      {:error, _} -> {:error, {:retry, :ticket_notice_unavailable}}
      _ -> {:error, {:failed, :invalid_ticket_notice}}
    end
  end

  @doc "原活动命中后查找同一收件人的冻结角色。"
  def reconcile_subscription(
        %{type: :subs_ticket_scan, payload: data, meta: meta} = source,
        recipient
      ) do
    original = Map.merge(data, %{ticket_ref: data.target_ref, occurrence_ref: data.origin_ref})
    key = Jason.encode!([data.scope_ref, data.action, data.origin_ref, recipient])

    with {:ok, _} <- NoticeAuthority.verify_subscription(source),
         {:ok, role} <- original_role(key, original, meta, recipient) do
      reconcile(original, meta, recipient, role)
    end
  end

  defp original_role(key, original, meta, recipient) do
    case Repo.get_by(EventHub.Model.Event, type: "ticket_noticed", business_key: key) do
      nil ->
        {:ok, :absent}

      record ->
        with {:ok, event} <- EventHub.verify_source(NoticeFact.registry!(), record),
             fields = [
               :action,
               :actor_id,
               :sequence,
               :activity_ref,
               :occurrence_ref,
               :scope_ref,
               :community_ref,
               :ticket_ref
             ],
             true <- Map.take(event.payload, fields) == Map.take(original, fields),
             true <- event.payload.recipient_id == recipient,
             true <- event.meta.operation_ref == meta.operation_ref,
             true <- event.meta.occurred_at == meta.occurred_at do
          NoticeAuthority.current_in_transaction(event.payload, event.meta)
        else
          _ -> {:error, :invalid_ticket_notice}
        end
    end
  end

  defp reconcile(data, meta, recipient, role) do
    occurrence = data.action <> ":" <> data.occurrence_ref

    fact = %{
      recipient_id: recipient,
      actor_id: data.actor_id,
      scope: {:binding, data.scope_ref},
      target_ref: data.ticket_ref,
      source: {:ticket, String.to_existing_atom(data.action), data.occurrence_ref, data.sequence},
      occurred_at: meta.occurred_at,
      proof: :confirmed
    }

    with {:ok, matches} <-
           Subs.ticket_subscription_evidence_in_transaction(occurrence, data.scope_ref, recipient) do
      evidence =
        case role do
          :absent ->
            matches

          :confirmed ->
            Map.put(matches, {:ticket, occurrence}, %{
              role: :proven,
              authorized: true,
              revoked: false,
              inbox: {data.sequence, data.sequence},
              email: nil
            })

          :withdrawn ->
            Map.put(matches, {:ticket, occurrence}, %{
              role: :proven,
              authorized: false,
              revoked: true,
              inbox: nil,
              email: nil
            })
        end

      Messaging.reconcile_ticket_in_transaction(fact, evidence)
    end
  end
end
