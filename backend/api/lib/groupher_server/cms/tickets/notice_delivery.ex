defmodule GroupherServer.CMS.Tickets.NoticeDelivery do
  @moduledoc """
  同一原发生和收件人只交付一次。重验只能缩小原名单。

      EventHub -> original scope and audience -> Messaging Single
  """

  use GroupherServer.EventHub, key: :ticket_notice, isolated: true, test_only: true
  alias GroupherServer.{CMS, EventHub, Messaging, Repo}
  alias CMS.Articles.MutationLock
  alias CMS.Model.BindingInstance
  alias CMS.Tickets.{NoticeAuthority, NoticeFact}

  listen([:ticket_noticed, :ticket_notice_rechecked])

  @impl true
  def work_keys(event), do: [{:target, {:user, [event.payload.recipient_id]}}]

  @impl true
  def handle(%EventHub.Event{type: :ticket_notice_rechecked, payload: data, meta: meta}, callback) do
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
    with true <- NoticeFact.enabled?(),
         true <- callback.item_key == Jason.encode!([:target, :user, [data.recipient_id]]),
         true <- meta.suboperation_ref == "#{data.scope_ref}:#{data.recipient_id}",
         %BindingInstance{} = instance <- Repo.get(BindingInstance, data.scope_ref),
         ids = [data.ticket_ref | Enum.map(Jason.decode!(data.basis), &hd/1)],
         {:ok, :pass} <- MutationLock.admit(ids, [instance.community_id], :exclusive),
         {:ok, proof} <- NoticeAuthority.current(data, meta),
         {:ok, _} <-
           Messaging.record_ticket_notice_in_transaction(%{
             recipient_id: data.recipient_id,
             actor_id: data.actor_id,
             scope: {:binding, data.scope_ref},
             source:
               {:ticket, String.to_existing_atom(data.action), data.occurrence_ref, data.sequence},
             occurred_at: meta.occurred_at,
             proof: proof
           }) do
      {:ok, :completed}
    else
      {:error, :invalid_ticket_notice} -> {:error, {:failed, :invalid_ticket_notice}}
      {:error, _} -> {:error, {:retry, :ticket_notice_unavailable}}
      _ -> {:error, {:failed, :invalid_ticket_notice}}
    end
  end
end
