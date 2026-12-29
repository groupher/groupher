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
  alias EventHub.Model.Event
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
         {:ok, fact, domain} <- first_delivery_source(root),
         {:ok, :eligible} <- Matches.verify_delivery(match, fact, domain),
         {:ok, _} <- project_recipient(fact, domain, match) do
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

      {:ok, :recovery_only} ->
        {:ok, :completed}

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

  defp first_delivery_source(root) do
    case PostPublicationScan.locked_source(root) do
      {:error, :post_recovery_deadline_unverified} = error ->
        if is_integer(root.payload[:recovery_deadline]), do: {:ok, :recovery_only}, else: error

      result ->
        result
    end
  end

  @doc "在原恢复扫描页内复核并投影仍有效的首发订阅。"
  def recover_in_transaction(match, fact, domain) do
    case Matches.verify_delivery(match, fact, domain) do
      {:ok, :eligible} -> project_recipient(fact, domain, match)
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
          with {:ok, mode} <- direct_projection_mode(source, type),
               {:ok, domain} <- Map.fetch(domains, fact.community_ref),
               {:ok, matches} <- recipient_matches(source_id, recipient, fact, domain, nil) do
            project(fact, recipient, matches, groups, receipts, mode)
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

  defp direct_projection_mode(%{original_visibility?: true}, :post_direct_revoked) do
    {:ok, :continuous}
  end

  defp direct_projection_mode(_, :post_direct_revoked), do: {:ok, :existing}
  defp direct_projection_mode(source, _), do: PostPublicationScan.first_delivery_boundary(source)

  @doc "按同一次编辑、原绑定和收件人复核已有话题理由。"
  def edit_evidence(operation_ref, scope_ref, recipient_id) do
    if Repo.in_transaction?() do
      matches =
        Repo.all(
          from(m in Match,
            where: m.authorization_type == :public_post_topic and m.topic_revision > 1,
            where: m.operation_ref == ^operation_ref and m.scope_ref == ^scope_ref,
            where: m.recipient_id == ^recipient_id
          )
        )

      with {:ok, verified} <- verify_matches(matches, nil, nil, nil),
           {:ok, references} <-
             Subs.ResourceEvents.reference_evidence(operation_ref, scope_ref, recipient_id) do
        {:ok, Map.merge(subscription_evidence(verified), references)}
      end
    else
      {:error, :topic_source_unverified}
    end
  end

  @doc "复核同一收件人与原发生的已写入订阅依据，再统一投影。"
  def project_recipient(
        _fact,
        _domain,
        %Match{
          authorization_type: :public_post_topic,
          topic_evidence: %{"coverage" => "tag_history", "actor_id" => actor}
        } = match
      ) do
    with true <- Repo.in_transaction?() and is_integer(actor) and actor > 0,
         {:ok, evidence} <- tag_evidence(match),
         false <- match.recipient_id == actor do
      Messaging.reconcile_article_edit_mention_in_transaction(%{
        recipient_id: match.recipient_id,
        actor_id: actor,
        scope: {:binding, match.scope_ref},
        target_ref: match.target_ref,
        occurred_at: match.occurred_at,
        source: {:tag, match.operation_ref, evidence},
        proof: :confirmed
      })
    else
      true -> {:ok, :self_authored}
      false -> {:error, :topic_source_unverified}
      {:error, _} = error -> error
    end
  end

  def project_recipient(fact, _, %Match{topic_revision: revision} = match)
      when is_integer(revision) and revision > 1 do
    recipient = match.recipient_id

    with %CMS.Model.ArticleEvent{actor_id: actor} <-
           Repo.get_by(CMS.Model.ArticleEvent,
             operation_ref: match.operation_ref,
             article_id: match.target_ref,
             after_snapshot_id: match.selection_ref,
             type: :publish
           ),
         true <- is_integer(actor) and actor > 0 and actor != recipient,
         {:ok, direct} <-
           CMS.post_edit_mention_evidence(match.operation_ref, match.scope_ref, recipient),
         {:ok, subscriptions} <- edit_evidence(match.operation_ref, match.scope_ref, recipient) do
      Messaging.reconcile_article_edit_mention_in_transaction(%{
        recipient_id: recipient,
        actor_id: actor,
        scope: {:binding, match.scope_ref},
        target_ref: match.target_ref,
        occurred_at: fact.occurred_at,
        source: {:edit, match.operation_ref, Map.merge(direct, subscriptions)},
        proof: :confirmed
      })
    else
      false -> {:ok, :self_authored}
      nil -> {:error, :topic_source_unverified}
      {:error, _} = error -> error
    end
  end

  def project_recipient(%{author_id: id}, _, %{recipient_id: id}), do: {:ok, :self_authored}

  def project_recipient(
        fact,
        domain,
        %Match{source_event_id: source_id, recipient_id: recipient} = match
      ) do
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with {:ok, matches} <- recipient_matches(source_id, recipient, fact, domain, match),
         {:ok, groups} <- CMS.publication_mention_receipts([{fact, recipient}]),
         {:ok, receipts} <- Map.fetch(groups, key) do
      project(fact, recipient, matches, groups, receipts, :continuous)
    else
      :error -> {:error, :direct_evidence_pending}
      {:error, _} = error -> error
    end
  end

  @doc "沿用 P1 原身份、源事件与直接提及凭据，禁止按快照再建一条首发。"
  def reference_publication(fact, recipient) do
    key = {fact.occurrence_ref, fact.scope_ref, recipient}

    with %Event{id: source_id} <-
           Repo.get_by(Event,
             type: "post_first_visible",
             business_key: Jason.encode!([fact.occurrence_ref])
           ),
         {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             source_id,
             :post_first_visible,
             1
           ),
         {:ok, ^fact, domain} <- PostPublicationScan.locked_source(root),
         {:ok, matches} <- recipient_matches(source_id, recipient, fact, domain, nil),
         {:ok, groups} <- CMS.publication_mention_receipts([{fact, recipient}]),
         {:ok, receipts} <- Map.fetch(groups, key) do
      project(fact, recipient, matches, groups, receipts, :continuous)
    else
      {:error, _} = error -> error
      _ -> {:error, :reference_scope_unverified}
    end
  end

  defp recipient_matches(source_id, recipient, fact, domain, verified_match) do
    topic_delivery? = match?(%Match{authorization_type: :public_post_topic}, verified_match)
    topics? = Subs.Config.topics_enabled?() and (topic_delivery? or topic_routed?(source_id))
    types = if topics?, do: [:public_post, :public_post_topic], else: [:public_post]

    matches =
      Repo.all(
        from(m in Match,
          where: m.authorization_type in ^types,
          where: m.occurrence_ref == ^fact.occurrence_ref and m.recipient_id == ^recipient
        )
      )

    if Enum.all?(matches, &(&1.source_event_id == source_id and &1.scope_ref == fact.scope_ref)) do
      with {:ok, admitted} <- delivery_matches(matches, source_id) do
        verify_matches(admitted, fact, domain, verified_match)
      end
    else
      {:error, :match_conflict}
    end
  end

  defp topic_routed?(source_id) do
    case Repo.get(Event, source_id) do
      %Event{type: "post_first_visible", expected_routes: routes} ->
        runner_route?(routes, "controlled_topic_scan")

      _ ->
        false
    end
  end

  defp delivery_matches(matches, source_id) do
    {topics, community} = Enum.split_with(matches, &(&1.authorization_type == :public_post_topic))
    refs = Enum.map(topics, & &1.match_ref)

    if refs == [] do
      {:ok, community}
    else
      events =
        Repo.all(
          from(e in Event,
            where: e.type == "subs_post_topic_matched" and e.payload_version == 1,
            where: e.causation_id == ^source_id and e.suboperation_ref in ^refs
          )
        )
        |> Enum.group_by(& &1.suboperation_ref)

      Enum.reduce_while(topics, {:ok, community}, fn match, {:ok, admitted} ->
        case events[match.match_ref] do
          [event] ->
            cond do
              not Subs.TopicEvents.valid_stored_record?(event, match) ->
                {:halt, {:error, :topic_source_unverified}}

              runner_route?(event.expected_routes, "isolated_topic_inbox") ->
                {:cont, {:ok, [match | admitted]}}

              is_binary(event.expected_routes["unused_reason"]) ->
                {:cont, {:ok, admitted}}

              true ->
                {:halt, {:error, :topic_source_unverified}}
            end

          _ ->
            {:halt, {:error, :topic_source_unverified}}
        end
      end)
    end
  end

  defp runner_route?(routes, key) do
    match?(%{"execution" => "runner", "isolated" => true}, get_in(routes, ["listeners", key]))
  end

  defp project(%{author_id: id}, id, _, _, _, _), do: {:ok, :self_authored}

  defp project(fact, recipient, matches, groups, receipts, mode) do
    with {:ok, evidence} <- direct_evidence(fact, receipts),
         {:ok, references} <-
           Subs.ResourceEvents.reference_evidence(
             fact.selection_operation_ref,
             fact.scope_ref,
             recipient
           ) do
      Messaging.reconcile_isolated_post_in_transaction(
        fact,
        recipient,
        %{receipts: groups, evidence: evidence, projection: mode},
        Map.merge(subscription_evidence(matches), references)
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

  defp tag_evidence(match) do
    rows =
      Repo.all(
        from(m in Match,
          where: m.authorization_type == :public_post_topic,
          where: m.operation_ref == ^match.operation_ref and m.scope_ref == ^match.scope_ref,
          where: m.recipient_id == ^match.recipient_id,
          order_by: m.condition_id
        )
      )

    with true <- Enum.any?(rows, &(&1.match_ref == match.match_ref)),
         true <- Enum.all?(rows, &same_tag_origin?(&1, match)),
         {:ok, verified} <- verify_matches(rows, nil, nil, nil) do
      {:ok, subscription_evidence(verified)}
    else
      false -> {:error, :topic_source_unverified}
      {:error, _} = error -> error
    end
  end

  defp same_tag_origin?(row, match) do
    fields = ~w(source_event_id occurrence_ref operation_ref occurred_at target_ref selection_ref
                community_ref scope_ref recipient_id topic_revision topic_snapshot_id
                member_id private_boundary)a

    Map.take(row, fields) == Map.take(match, fields) and
      row.source_event_id == row.occurrence_ref and
      is_nil(row.member_id) == is_nil(row.private_boundary) and
      row.topic_evidence["coverage"] == "tag_history" and
      row.topic_evidence["actor_id"] == match.topic_evidence["actor_id"]
  end

  defp verify_matches(matches, fact, domain, verified_match) do
    Enum.reduce_while(matches, {:ok, []}, fn match, {:ok, verified} ->
      case match_eligibility(match, fact, domain, verified_match) do
        {:ok, status} when status in [:eligible, :terminated, :suspended] ->
          {:cont, {:ok, [{match, status} | verified]}}

        {:ok, :pending} ->
          {:halt, {:error, :topic_source_unverified}}

        {:error, _} = error ->
          {:halt, error}
      end
    end)
  end

  defp match_eligibility(match, _, _, match), do: {:ok, :eligible}

  defp match_eligibility(
         %Match{authorization_type: :public_post_topic} = match,
         _fact,
         _domain,
         _
       ) do
    Subs.TopicMatches.verify_delivery(match)
  end

  defp match_eligibility(match, fact, domain, _), do: Matches.verify_delivery(match, fact, domain)

  defp subscription_evidence(matches) do
    Map.new(matches, fn {match, status} ->
      {{:subscription, match.match_ref},
       %{
         role: :proven,
         authorized: status != :suspended,
         revoked: status == :terminated,
         inbox:
           if(status != :suspended, do: {match.channel_generation, match.channel_generation}),
         email: Subs.EmailAuthorization.channel(match, status == :eligible)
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
