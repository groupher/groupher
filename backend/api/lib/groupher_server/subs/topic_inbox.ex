defmodule GroupherServer.Subs.TopicInbox do
  @moduledoc """
  独立隔离装配中的话题站内交接。

      原话题事件 -> 原 P1 与活动期 -> 统一站内理由
  """
  use GroupherServer.EventHub, key: :isolated_topic_inbox, isolated: true, test_only: true

  alias GroupherServer.{CMS, EventHub, Messaging, Subs}

  listen([:subs_post_topic_matched])

  @doc "显式隔离装配，保存 Match 前固定实际路由。"
  def registry! do
    EventHub.assemble_isolated!(
      [Subs.TopicEvents, __MODULE__],
      [isolated_topic_inbox: :runner],
      [subs_post_topic_choice_changed: "isolated topic recheck evidence"],
      %{instance: "meh-09", build: "topic-inbox"}
    )
  end

  @impl true
  def handle(event, _) do
    case reconcile_in_transaction(registry!(), event.id) do
      {:ok, _} -> {:ok, :completed}
      {:error, reason} -> {:error, {:retry, reason}}
    end
  end

  @doc "在领取事务内核验并投影原依据，可用于对同一依据重查。"
  def reconcile_in_transaction(registry, event_id) do
    case Subs.TopicMatches.delivery_evidence(registry, event_id) do
      {:ok, %{fact: fact, match: match, eligibility: :eligible}} ->
        deliver(fact, match)

      {:ok, %{fact: fact, match: match, eligibility: :terminated}} ->
        withdraw(fact, match)

      _ ->
        {:error, :topic_inbox_pending}
    end
  end

  defp deliver(fact, match) do
    recipient = match.recipient_id
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with {:ok, groups} <- CMS.publication_mention_receipts([{fact, recipient}]),
         {:ok, receipts} <- Map.fetch(groups, key),
         {:ok, evidence} <- direct_evidence(fact, receipts) do
      reason = %{
        role: :proven,
        authorized: true,
        revoked: false,
        inbox: {match.channel_generation, match.channel_generation},
        email: nil
      }

      Messaging.reconcile_isolated_post_in_transaction(
        fact,
        recipient,
        %{receipts: groups, evidence: evidence},
        %{{:subscription, match.match_ref} => reason}
      )
    else
      :error -> {:error, :direct_evidence_pending}
      {:error, _} = error -> error
    end
  end

  defp direct_evidence(_, []), do: {:ok, %{}}

  defp direct_evidence(fact, receipts) do
    Messaging.direct_mention_evidence_in_transaction(Enum.map(receipts, &{fact, &1}))
  end

  defp withdraw(fact, match) do
    notice = %{
      recipient_id: match.recipient_id,
      actor_id: fact.author_id,
      scope: {:binding, fact.scope_ref},
      target_ref: fact.target_ref,
      occurred_at: fact.occurred_at,
      source: {:publication, fact.occurrence_ref, %{}},
      proof: :subscription_withdrawn
    }

    Messaging.withdraw_isolated_post_subscription_in_transaction(notice, match.match_ref)
  end
end
