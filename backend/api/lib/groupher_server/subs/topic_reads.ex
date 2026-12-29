defmodule GroupherServer.Subs.TopicReads do
  @moduledoc """
  批量核验话题原交接、当前公开范围和原站内渠道资格。

      原通知锚点 -> 话题 Match 与 P1 -> 当前公开范围和活动期
  """

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias EventHub.Model.Event
  alias Subs.Model.{Condition, ConditionChannel, Match, RuleDomain, Subscription}

  @origin_keys ~w(community_ref scope_ref target_ref occurrence_ref selection_ref operation_ref
                  rule_boundary post_generation post_enabled_from_boundary)a
  @p1_payload ~w(occurrence_ref target_ref scope_ref selection_ref community_ref)a

  @doc "读取单个收件人的原话题凭据，整批校验，使用普通 SELECT。"
  def verify(recipient, anchors)
      when is_integer(recipient) and recipient > 0 and is_list(anchors) and
             length(anchors) in 1..100 do
    with true <- Repo.in_transaction?(),
         true <- Enum.all?(anchors, &valid_anchor?/1),
         input = Map.new(anchors, &{&1.match_ref, &1}),
         true <- map_size(input) == length(anchors),
         rows = read_rows(recipient, Map.keys(input)),
         true <- length(rows) == length(anchors),
         occurrences = Enum.map(rows, fn {match, _, _, _} -> publication_ref(match) end),
         {:ok, facts} <- CMS.read_post_publication_proofs(Enum.uniq(occurrences)) do
      read_results(rows, input, facts)
    else
      _ -> {:error, :topic_unverified}
    end
  end

  def verify(_, _), do: {:error, :topic_unverified}

  defp valid_anchor?(%{
         match_ref: match_ref,
         scope_ref: scope,
         occurrence_ref: occurrence,
         actor_id: actor,
         occurred_at: %DateTime{},
         generation: generation
       }) do
    uuid?(match_ref) and uuid?(occurrence) and is_integer(scope) and scope > 0 and
      is_integer(actor) and actor > 0 and is_integer(generation) and generation > 0
  end

  defp valid_anchor?(_), do: false

  defp uuid?(ref), do: is_binary(ref) and Ecto.UUID.cast(ref) == {:ok, ref}

  defp read_rows(recipient, refs) do
    Repo.all(
      from(m in Match,
        join: s in Subscription,
        on:
          s.id == m.subscription_id and s.community_ref == m.community_ref and
            s.user_id == m.recipient_id and s.option_type == :post_topic and
            s.resource_scope_ref == 0,
        join: c in Condition,
        on:
          c.id == m.condition_id and c.subscription_id == s.id and
            c.community_ref == m.community_ref and c.option_type == :post_topic and
            c.resource_scope_ref == 0,
        join: ch in ConditionChannel,
        on: ch.condition_id == c.id and ch.channel_type == :inbox,
        join: d in RuleDomain,
        on: d.community_ref == m.community_ref,
        join: topic in Event,
        on:
          topic.type == "subs_post_topic_matched" and topic.payload_version == 1 and
            topic.causation_id == m.source_event_id and
            topic.suboperation_ref == type(m.match_ref, :string),
        join: p1 in Event,
        on:
          p1.id == m.source_event_id and
            p1.type in ["post_first_visible", "subs_post_topic_selection", "subs_post_topic_tags"] and
            p1.payload_version == 1,
        left_join: edit in CMS.Model.ArticleEvent,
        on:
          p1.type == "subs_post_topic_selection" and edit.type == :publish and
            edit.article_id == m.target_ref and edit.operation_ref == m.operation_ref and
            edit.after_snapshot_id == m.selection_ref,
        join: history in subquery(Subs.TopicMatches.selection_history_query()),
        on:
          (p1.type == "post_first_visible" and history.occurrence_ref == m.occurrence_ref) or
            (p1.type in ["subs_post_topic_selection", "subs_post_topic_tags"] and
               type(history.occurrence_ref, :string) ==
                 fragment("? ->> 'publication_ref'", p1.payload)),
        where:
          m.match_ref in ^refs and m.recipient_id == ^recipient and
            m.authorization_type == :public_post_topic and m.condition_option_type == :post_topic,
        select:
          {m, topic, p1,
           %{
             ended:
               not is_nil(d.retired_at) or is_nil(d.post_enabled_from_boundary) or
                 d.post_generation != m.post_generation or
                 d.post_enabled_from_boundary != m.post_enabled_from_boundary or
                 not is_nil(s.cancelled_at_boundary) or not is_nil(c.ended_at_boundary) or
                 c.active_period != m.active_period or ch.generation != m.channel_generation or
                 ch.enabled_from_boundary != m.channel_start,
             edit_actor: edit.actor_id,
             edit_sequence: edit.sequence,
             paused: c.paused,
             condition_start: c.active_from_boundary,
             boundary: d.boundary,
             republished: history.republished,
             semantics: c.topic_semantics,
             topic_digest: c.topic_digest,
             topic_query: c.topic_query
           }}
      )
    )
  end

  defp read_results(rows, input, facts) do
    Enum.reduce_while(rows, {:ok, %{}}, fn {match, topic_row, p1_row, current}, {:ok, acc} ->
      anchor = Map.fetch!(input, match.match_ref)

      with false <- Map.has_key?(acc, match.match_ref),
           %{fact: fact, status: access} = proof <- facts[publication_ref(match)],
           true <- access in [:public, :unavailable, :terminated],
           true <- valid_origin?(match, anchor, fact, p1_row, current),
           true <- Subs.TopicEvents.valid_stored_record?(topic_row, match),
           true <- valid_source?(p1_row, match, fact) do
        source = Map.put(fact, :private_boundary, p1_row.payload["private_boundary"])

        access =
          if Subs.TopicMembership.status(match, source) == :eligible,
            do: access,
            else: :terminated

        result = %{
          access: access,
          eligibility: eligibility(match, current, %{proof | status: access}),
          actor_id: anchor.actor_id,
          match: match
        }

        {:cont, {:ok, Map.put(acc, match.match_ref, result)}}
      else
        _ -> {:halt, {:error, :topic_unverified}}
      end
    end)
  end

  defp publication_ref(match), do: match.topic_evidence["publication_ref"] || match.occurrence_ref

  defp valid_origin?(match, anchor, fact, event, current) do
    keys =
      if event.type == "post_first_visible",
        do: @origin_keys,
        else: @origin_keys -- [:selection_ref, :occurrence_ref, :operation_ref, :rule_boundary]

    Map.take(match, keys) == Map.take(fact, keys) and
      anchor.scope_ref == match.scope_ref and valid_actor?(match, anchor, fact, event, current) and
      match.recipient_id != anchor.actor_id and
      DateTime.compare(anchor.occurred_at, match.occurred_at) == :eq and
      DateTime.compare(match.occurred_at, event.occurred_at) == :eq and
      anchor.generation == match.channel_generation and
      match.topic_snapshot_id == match.selection_ref and
      match.topic_evidence["scope_ref"] == fact.scope_ref and
      match.topic_evidence["authority"] == "public_post" and
      match?(<<_::binary-size(64)>>, match.topic_evidence["condition_digest"])
  end

  defp valid_actor?(match, anchor, fact, %{type: "post_first_visible"}, _) do
    Map.get(anchor, :occurrence_type, :publication) == :publication and
      anchor.occurrence_ref == match.occurrence_ref and anchor.actor_id == fact.author_id
  end

  defp valid_actor?(match, anchor, _, %{type: "subs_post_topic_tags"} = event, _) do
    Map.get(anchor, :occurrence_type) == :tag and anchor.occurrence_ref == match.operation_ref and
      anchor.actor_id == event.payload["actor_id"] and
      anchor.actor_id == match.topic_evidence["actor_id"]
  end

  defp valid_actor?(match, anchor, _, event, current) do
    Map.get(anchor, :occurrence_type) == :edit and anchor.occurrence_ref == match.operation_ref and
      anchor.actor_id == current.edit_actor and current.edit_sequence == event.payload["sequence"]
  end

  defp valid_source?(%{type: "subs_post_topic_tags"} = event, match, fact) do
    payload = event.payload
    evidence = match.topic_evidence

    evidence["coverage"] == "tag_history" and
      match.occurrence_ref == event.id and match.operation_ref == event.operation_ref and
      event.suboperation_ref == to_string(fact.scope_ref) and
      event.business_key == Jason.encode!([fact.occurrence_ref, payload["revision"]]) and
      payload["publication_ref"] == fact.occurrence_ref and
      payload["selection_ref"] == match.selection_ref and
      payload["boundary"] == match.rule_boundary and
      payload["target_ref"] == fact.target_ref and payload["scope_ref"] == fact.scope_ref and
      payload["community_ref"] == fact.community_ref and
      payload["post_generation"] == fact.post_generation and
      evidence["tag_revision"] == payload["revision"] and
      evidence["tag_digest"] == payload["tag_digest"] and
      payload["private_boundary"] == match.private_boundary and
      is_nil(match.member_id) == is_nil(match.private_boundary)
  end

  defp valid_source?(%{type: "subs_post_topic_selection"} = event, match, fact) do
    payload = event.payload
    evidence = match.topic_evidence

    evidence["coverage"] == "selection_history" and match.topic_revision > 1 and
      match.occurrence_ref == event.id and match.operation_ref == event.operation_ref and
      event.suboperation_ref == to_string(fact.scope_ref) and
      event.business_key == Jason.encode!([fact.occurrence_ref, payload["sequence"]]) and
      payload["publication_ref"] == fact.occurrence_ref and
      payload["selection_ref"] == match.selection_ref and
      payload["boundary"] == match.rule_boundary and
      payload["target_ref"] == fact.target_ref and payload["scope_ref"] == fact.scope_ref and
      payload["community_ref"] == fact.community_ref and
      evidence["versions"] ==
        Map.take(payload, ~w(article_revision binding_revision resource_revision))
  end

  defp valid_source?(event, match, fact) do
    match.topic_revision == 1 and
      match.topic_evidence["coverage"] in ["first_publication", "selection_history"] and
      valid_p1?(event, fact)
  end

  defp valid_p1?(event, fact) do
    payload = Map.new(@p1_payload, &{Atom.to_string(&1), Map.fetch!(fact, &1)})

    payload =
      case Map.get(fact, :private_boundary) do
        nil -> payload
        boundary -> Map.put(payload, "private_boundary", boundary)
      end

    Map.delete(event.payload, "recovery_deadline") == payload and
      event.business_key == Jason.encode!([fact.occurrence_ref]) and
      event.operation_ref == fact.operation_ref and
      event.suboperation_ref == fact.suboperation_ref and
      DateTime.compare(event.occurred_at, fact.occurred_at) == :eq and is_nil(event.causation_id)
  end

  defp eligibility(_, _, %{status: :terminated}), do: :terminated

  defp eligibility(match, current, proof) do
    cond do
      current.ended ->
        :terminated

      current.paused ->
        :suspended

      current.condition_start != match.condition_start ->
        :terminated

      current.boundary < match.rule_boundary ->
        :pending

      current.semantics != match.topic_evidence["semantics"] ->
        :pending

      is_integer(match.topic_evidence["tag_revision"]) and
          Subs.TopicTagHistory.supported?(current.topic_query) ->
        {:ok, status} = Subs.TopicMatches.read_tag_eligibility(match, current, proof)
        status

      not Subs.TopicRules.selection_covered?(current.topic_query) ->
        :pending

      proof.status != :public ->
        :pending

      proof.current_selection_ref != match.topic_snapshot_id ->
        :pending

      current.republished and match.topic_evidence["coverage"] == "first_publication" ->
        :pending

      true ->
        :eligible
    end
  end
end
