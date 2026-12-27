defmodule GroupherServer.Subs.MatchEvents do
  @moduledoc """
  仅用于显式隔离装配的站内 Match 交接与投影前复核。

      Match -> EventHub -> 原公开来源和本人站内资格复核

  统一站内入口接入前，有效交接不得提交为已确认投影。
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

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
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
         {:ok, :eligible} <- Matches.verify_delivery(match, fact, domain) do
      {:error, {:retry, :subs_match_messaging_prerequisite}}
    else
      false ->
        {:error, {:failed, :match_conflict}}

      {:ok, :terminated} ->
        {:ok, :completed}

      {:error, :post_scan_terminated} ->
        {:ok, :completed}

      {:error, reason} when reason in [:match_conflict, :post_scan_conflict] ->
        {:error, {:failed, reason}}

      {:error, _} ->
        {:error, {:retry, :subs_match_source_unavailable}}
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
