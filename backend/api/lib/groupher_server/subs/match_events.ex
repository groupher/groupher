defmodule GroupherServer.Subs.MatchEvents do
  @moduledoc """
  仅用于显式隔离装配的站内 Match 交接与投影前复核。

      Match -> EventHub -> 原公开来源和本人站内资格复核

  仅联验已证明没有同次直接提及的订阅；生产站内入口不接入此监听器。
  """
  use GroupherServer.EventHub, key: :isolated_subs_inbox, isolated: true, test_only: true

  event(:subs_match_created,
    required: [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    identity: [:match_ref],
    compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    validator: :valid?,
    require_suboperation: true
  )

  listen([:subs_match_created])

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias Subs.Persist.Matches

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc false
  @impl true
  def handle(event, _) do
    if @test_build and Application.get_env(:groupher_server, :post_publication_joint, false) and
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
         true <- root.payload == Map.take(match, Map.keys(root.payload)),
         {:ok, fact, domain} <- PostPublicationScan.locked_source(root),
         {:ok, :eligible} <- Matches.verify_delivery(match, fact, domain),
         {:ok, _} <- project_subscription(match, fact) do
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

      {:error, {:retry, _}} = error ->
        error

      {:error, _} ->
        {:error, {:retry, :subs_match_source_unavailable}}
    end
  end

  defp project_subscription(%{recipient_id: id}, %{author_id: id}), do: {:ok, :self_authored}

  defp project_subscription(match, fact) do
    occurrence = fact.occurrence_ref
    recipient = match.recipient_id

    {:ok, direct?} = CMS.publication_mention_receipt?(occurrence, fact.scope_ref, recipient)

    if direct? do
      {:error, {:retry, :subs_match_direct_evidence_pending}}
    else
      evidence = %{
        {:subscription, match.match_ref} => %{
          role: :proven,
          authorized: true,
          revoked: false,
          inbox: {match.channel_generation, match.channel_generation},
          email: nil
        }
      }

      Messaging.reconcile_isolated_post_subscription_in_transaction(%{
        recipient_id: recipient,
        actor_id: fact.author_id,
        scope: {:binding, fact.scope_ref},
        occurred_at: fact.occurred_at,
        target_ref: fact.target_ref,
        source: {:publication, occurrence, evidence},
        proof: :confirmed
      })
    end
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
