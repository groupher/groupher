defmodule GroupherServer.Subs.TopicInbox do
  @moduledoc """
  独立隔离装配中的话题站内交接。

      原话题事件 -> 原 P1 与活动期 -> 统一站内理由
  """
  use GroupherServer.EventHub, key: :isolated_topic_inbox, isolated: true

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias Subs.Model.Match
  alias Subs.Persist.Matches

  listen([:subs_post_topic_matched])

  @doc "显式隔离装配，保存 Match 前固定实际路由。"
  if Application.compile_env(:groupher_server, :env) == :test do
    def registry! do
      EventHub.assemble_fixture!(
        [Subs.TopicEvents, __MODULE__],
        [isolated_topic_inbox: :runner],
        [subs_post_topic_choice_changed: "isolated topic recheck evidence"],
        [],
        %{instance: "meh-09", build: "topic-inbox"}
      )
    end
  else
    def registry!, do: raise(ArgumentError, "controlled topic snapshot unavailable")
  end

  @impl true
  def handle(event, _) do
    registry =
      case EventHub.live_registry(:post_subscriptions) do
        {:ok, %{post_topics: true} = live} -> live
        _ -> registry!()
      end

    case reconcile_in_transaction(registry, event.id) do
      {:ok, _} -> {:ok, :completed}
      {:error, reason} -> {:error, {:retry, reason}}
    end
  end

  @doc "在领取事务内核验并投影原依据，可用于对同一依据重查。"
  def reconcile_in_transaction(registry, event_id) do
    case Subs.TopicMatches.delivery_evidence(registry, event_id) do
      {:ok, %{fact: fact, match: match, eligibility: :eligible} = evidence} ->
        with {:ok, :continuous} <-
               GroupherServer.CMS.post_subscription_first_delivery_boundary(evidence) do
          deliver(fact, match)
        end

      {:ok, %{fact: fact, match: match, eligibility: :terminated}} ->
        withdraw(fact, match)

      _ ->
        {:error, :topic_inbox_pending}
    end
  end

  @doc "重查只撤销已终止的原理由，避免对仍有效的理由重复投影。"
  def recheck_in_transaction(registry, event_id) do
    case Subs.TopicMatches.delivery_evidence(registry, event_id) do
      {:ok, %{fact: fact, match: match, eligibility: :terminated}} ->
        withdraw(fact, match)

      {:ok, %{eligibility: status}} when status in [:eligible, :suspended] ->
        {:ok, status}

      _ ->
        {:error, :topic_inbox_pending}
    end
  end

  @doc "恢复单项以当前收件人的原 Match 合并全部有效站内依据。"
  def recover_in_transaction(fact, domain, %Match{} = match) do
    with {:ok, :eligible} <- recovery_status(match, fact, domain),
         {:ok, reasons} <- recovery_reasons(match, fact, domain) do
      deliver(fact, match.recipient_id, reasons)
    else
      {:ok, status} when status in [:terminated, :suspended] -> {:ok, status}
      {:ok, :pending} -> {:error, :topic_inbox_pending}
      {:error, _} = error -> error
    end
  end

  defp recovery_reasons(match, fact, domain) do
    query =
      from(row in Match,
        where:
          row.source_event_id == ^match.source_event_id and row.recipient_id == ^match.recipient_id and
            row.scope_ref == ^fact.scope_ref and row.occurrence_ref == ^fact.occurrence_ref,
        where: row.authorization_type in [:public_post, :public_post_topic]
      )

    query
    |> Repo.all()
    |> Enum.reduce_while({:ok, %{}}, fn row, {:ok, reasons} ->
      case recovery_status(row, fact, domain) do
        {:ok, status} when status in [:eligible, :terminated] ->
          {:cont, {:ok, Map.put(reasons, {:subscription, row.match_ref}, reason(row, status))}}

        {:ok, _} ->
          {:cont, {:ok, reasons}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp recovery_status(%Match{authorization_type: :public_post} = match, fact, domain) do
    Matches.verify_delivery(match, fact, domain)
  end

  defp recovery_status(%Match{authorization_type: :public_post_topic} = match, fact, domain) do
    if Subs.Config.topics_enabled?() do
      Subs.TopicMatches.recovery_eligibility(match, fact, domain)
    else
      {:ok, :pending}
    end
  end

  defp deliver(fact, match) do
    deliver(fact, match.recipient_id, %{{:subscription, match.match_ref} => reason(match, :eligible)})
  end

  defp reason(match, status) do
    %{
      role: :proven,
      authorized: true,
      revoked: status == :terminated,
      inbox: {match.channel_generation, match.channel_generation},
      email: nil
    }
  end

  defp deliver(fact, recipient, reasons) do
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with {:ok, groups} <- CMS.publication_mention_receipts([{fact, recipient}]),
         {:ok, receipts} <- Map.fetch(groups, key),
         {:ok, evidence} <- direct_evidence(fact, receipts) do
      Messaging.reconcile_isolated_post_in_transaction(
        fact,
        recipient,
        %{receipts: groups, evidence: evidence},
        reasons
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
