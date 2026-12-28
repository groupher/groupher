defmodule GroupherServer.Subs.MatchEvents do
  @moduledoc """
  受控装配的站内 Match 交接与投影前复核。

      Match -> EventHub -> 原公开来源和本人站内资格复核

  联合核验同一原发生上的完整直接提及与订阅依据。
  """
  use GroupherServer.EventHub, key: :isolated_subs_inbox, isolated: true

  event(:subs_match_created,
    required: [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    identity: [:match_ref],
    compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    validator: :valid?,
    require_suboperation: true
  )

  listen([:subs_match_created])

  import Ecto.Query
  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias Subs.Model.Match
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias Subs.Persist.Matches


  @doc false
  @impl true
  def handle(event, _) do
    if Subs.Config.publication_enabled?() and
         Repo.in_transaction?() do
      verify(event)
    else
      {:error, {:failed, :subs_match_consumer_disabled}}
    end
  end

  defp verify(event) do
    with {:ok, match} <- Matches.source(event),
         {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             match.source_event_id,
             :post_first_visible,
             1
           ),
         source = Map.delete(root.payload, :recovery_deadline),
         true <- source == Map.take(match, Map.keys(source)),
         {:ok, fact, domain} <- PostPublicationScan.locked_source(root),
         {:ok, :eligible} <- Matches.verify_delivery(match, fact, domain),
         {:ok, _} <- project(fact, match.recipient_id, [{match, :eligible}]) do
      {:ok, :completed}
    else
      false ->
        {:error, {:failed, :match_conflict}}

      {:ok, :terminated} ->
        {:ok, :completed}

      {:error, :post_scan_terminated} ->
        {:ok, :completed}

      {:error, reason} when reason in [:match_conflict, :post_scan_conflict] ->
        {:error, {:failed, reason}}

      {:error, :post_recovery_deadline_unverified = reason} ->
        {:error, {:retry, reason}}

      {:error, :direct_evidence_pending} ->
        {:error, {:retry, :subs_match_direct_evidence_pending}}

      {:error, {:retry, _}} = error ->
        error

      {:error, _} ->
        {:error, {:retry, :subs_match_source_unavailable}}
    end
  end

  @doc "在原恢复扫描页内复核并投影仍有效的首发订阅。"
  def recover_in_transaction(match, fact, domain) do
    case Matches.verify_delivery(match, fact, domain) do
      {:ok, :eligible} -> project(fact, match.recipient_id, [{match, :eligible}])
      {:ok, :terminated} -> {:ok, :terminated}
      {:error, _} = error -> error
    end
  end

  @doc "隔离联验由原提及触发，沿用相同的来源锁与完整依据，不分配第二个发生。"
  def project_direct_in_transaction(root, payload, type) do
    recipient = payload.recipient_id
    source_id = root.id

    with true <-
           Subs.Config.publication_enabled?(),
         true <- Repo.in_transaction?(),
         {:ok, %{fact: fact} = source} <- PostPublicationScan.locked_evidence(root),
         true <-
           payload.occurrence_ref == fact.occurrence_ref and payload.scope_ref == fact.scope_ref,
         {:ok, groups} <- CMS.publication_mention_receipts([{fact, recipient}]),
         {:ok, receipts} <- Map.fetch(groups, {fact.occurrence_ref, fact.scope_ref, recipient}),
         true <-
           Enum.any?(receipts, fn r ->
             r.instance_id == payload.instance_id and
               (type == :post_direct_requested or
                  (type == :post_direct_revoked and not is_nil(r.revoked_at)) or
                  (type == :post_direct_scope_closed and source.status == :terminated))
           end) do
      case source do
        %{status: :terminated} ->
          Messaging.withdraw_isolated_post_in_transaction(fact, recipient)

        %{status: :public, domain: {:ok, domains}} ->
          with {:ok, :continuous} <- PostPublicationScan.first_delivery_boundary(source),
               {:ok, domain} <- Map.fetch(domains, fact.community_ref) do
            project_direct(source_id, recipient, fact, domain, groups, receipts)
          end

        _ ->
          {:error, :direct_source_unavailable}
      end
    else
      false -> {:error, :direct_source_conflict}
      :error -> {:error, :direct_evidence_pending}
      {:error, _} = error -> error
    end
  end

  defp project_direct(source_id, recipient, fact, domain, groups, receipts) do
    matches =
      Repo.all(
        from(m in Match,
          where: m.authorization_type == :public_post,
          where: m.occurrence_ref == ^fact.occurrence_ref and m.recipient_id == ^recipient
        )
      )

    with true <- Enum.all?(matches, &(&1.source_event_id == source_id)),
         {:ok, verified} <- verify_matches(matches, fact, domain) do
      project(fact, recipient, verified, groups, receipts)
    else
      false -> {:error, :match_conflict}
      {:error, _} = error -> error
    end
  end

  defp project(%{author_id: id}, id, _matches), do: {:ok, :self_authored}

  defp project(fact, recipient, matches) do
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with {:ok, groups} <- CMS.publication_mention_receipts([{fact, recipient}]),
         {:ok, receipts} <- Map.fetch(groups, key) do
      project(fact, recipient, matches, groups, receipts)
    else
      :error -> {:error, :direct_evidence_pending}
      {:error, _} = error -> error
    end
  end

  defp project(%{author_id: id}, id, _, _, _), do: {:ok, :self_authored}

  defp project(fact, recipient, matches, groups, receipts) do
    with {:ok, evidence} <- direct_evidence(fact, receipts) do
      Messaging.reconcile_isolated_post_in_transaction(
        fact,
        recipient,
        %{receipts: groups, evidence: evidence},
        subscription_evidence(matches)
      )
    end
  end

  defp direct_evidence(_, []), do: {:ok, %{}}

  defp direct_evidence(fact, receipts) do
    case Messaging.direct_mention_evidence_in_transaction(Enum.map(receipts, &{fact, &1})) do
      {:error, :direct_preferences_disabled} -> {:error, :direct_evidence_pending}
      result -> result
    end
  end

  defp verify_matches(matches, fact, domain) do
    Enum.reduce_while(matches, {:ok, []}, fn match, {:ok, verified} ->
      case Matches.verify_delivery(match, fact, domain) do
        {:ok, status} -> {:cont, {:ok, [{match, status} | verified]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp subscription_evidence(matches) do
    Map.new(matches, fn {match, status} ->
      {{:subscription, match.match_ref},
       %{
         role: :proven,
         authorized: true,
         revoked: status == :terminated,
         inbox: {match.channel_generation, match.channel_generation},
         email: nil
       }}
    end)
  end

  @doc false
  def valid?(payload) do
    Enum.all?([:match_ref, :occurrence_ref, :target_ref], fn field ->
      value = Map.fetch!(payload, field)
      is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}
    end) and
      Enum.all?([:recipient_id, :scope_ref], fn field ->
        value = Map.fetch!(payload, field)
        is_integer(value) and value > 0
      end)
  end
end
