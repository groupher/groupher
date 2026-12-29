defmodule GroupherServer.Subs.TopicInbox do
  @moduledoc """
  受控快照中的话题站内交接。

      原话题事件 -> 原 P1 与活动期 -> 统一站内理由
  """
  use GroupherServer.EventHub, key: :isolated_topic_inbox, isolated: true

  alias GroupherServer.{EventHub, Messaging, Subs}
  alias Subs.Model.Match

  listen([:subs_post_topic_matched])

  @doc "从启动快照取得话题路由，测试环境允许显式隔离装配。"
  def registry! do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, %{post_topics: true} = live} -> live
      _ -> fixture_registry!()
    end
  end

  if Application.compile_env(:groupher_server, :env) == :test do
    defp fixture_registry! do
      EventHub.assemble_fixture!(
        [Subs.TopicEvents, __MODULE__],
        [isolated_topic_inbox: :runner],
        [
          subs_post_topic_selection: "isolated selection evidence only",
          subs_post_topic_tags: "isolated tag evidence only",
          subs_post_topic_choice_changed: "isolated topic recheck evidence"
        ],
        [],
        %{instance: "meh-09", build: "topic-inbox"}
      )
    end
  else
    defp fixture_registry!, do: raise(ArgumentError, "controlled topic snapshot unavailable")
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
      {:ok, %{fact: fact, match: match, eligibility: :eligible, domain: domain} = evidence} ->
        case GroupherServer.CMS.post_subscription_first_delivery_boundary(evidence) do
          {:ok, :continuous} ->
            Subs.MatchEvents.project_recipient(fact, domain, match)

          {:error, :post_recovery_deadline_unverified} = error ->
            if evidence.recovery_authorized?, do: {:ok, :recovery_only}, else: error
        end

      {:ok, %{fact: fact, match: match, eligibility: :terminated}} ->
        withdraw(fact, match)

      {:ok, %{eligibility: :suspended}} ->
        {:ok, :suspended}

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
  def recover_in_transaction(%{author_id: id}, _, %Match{recipient_id: id}) do
    {:ok, :self_authored}
  end

  def recover_in_transaction(fact, domain, %Match{authorization_type: :public_post} = match) do
    Subs.MatchEvents.recover_in_transaction(match, fact, domain)
  end

  def recover_in_transaction(fact, domain, %Match{authorization_type: :public_post_topic} = match) do
    case Subs.TopicMatches.recovery_eligibility(match, fact, domain) do
      {:ok, :eligible} ->
        Subs.MatchEvents.project_recipient(
          %{fact | occurred_at: match.occurred_at},
          domain,
          match
        )

      {:ok, status} when status in [:terminated, :suspended] ->
        {:ok, status}

      {:ok, :pending} ->
        {:error, :topic_inbox_pending}

      {:error, _} = error ->
        error
    end
  end

  defp withdraw(
         fact,
         %Match{topic_evidence: %{"coverage" => "tag_history", "actor_id" => actor}} = match
       ) do
    withdraw_fact(fact, match, actor, {:tag, match.operation_ref, %{}})
  end

  defp withdraw(fact, %Match{topic_revision: revision} = match)
       when is_integer(revision) and revision > 1 do
    with %GroupherServer.CMS.Model.ArticleEvent{actor_id: actor} <-
           GroupherServer.Repo.get_by(GroupherServer.CMS.Model.ArticleEvent,
             operation_ref: match.operation_ref,
             article_id: match.target_ref,
             after_snapshot_id: match.selection_ref,
             type: :publish
           ),
         true <- is_integer(actor) and actor > 0 do
      withdraw_fact(fact, match, actor, {:edit, match.operation_ref, %{}})
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp withdraw(fact, match) do
    withdraw_fact(fact, match, fact.author_id, {:publication, fact.occurrence_ref, %{}})
  end

  defp withdraw_fact(fact, match, actor, source) do
    notice = %{
      recipient_id: match.recipient_id,
      actor_id: actor,
      scope: {:binding, fact.scope_ref},
      target_ref: fact.target_ref,
      occurred_at: fact.occurred_at,
      source: source,
      proof: :subscription_withdrawn
    }

    Messaging.withdraw_isolated_post_subscription_in_transaction(notice, match.match_ref)
  end
end
