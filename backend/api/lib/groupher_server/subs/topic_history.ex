defmodule GroupherServer.Subs.TopicHistory do
  @moduledoc """
  按正式选版序列核对每一版原来源，锁内读当前公开范围。

      原 P1 -> 当前 Gate -> 有序选版 -> 原版本批量匹配
  """
  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Model.ArticleEvent
  alias EventHub.Model.Event

  @limit 128

  @doc "同一首发只由冻结选版或原首发事件之一驱动。"
  def selection_registered?(publication_ref) do
    Repo.exists?(
      from(e in Event,
        where: e.type == "subs_post_topic_selection" and e.payload_version == 1,
        where: fragment("? ->> 'publication_ref'", e.payload) == ^publication_ref
      )
    )
  end

  @doc "按原 P1 锁序取得当前选版和完整选版事件。缺少任一版时返回待查。"
  def load(registry, publication_ref, mode \\ :scan) do
    with %Event{id: id} <-
           Repo.get_by(Event,
             type: "post_first_visible",
             business_key: Jason.encode!([publication_ref])
           ),
         {:ok, publication, fact, domain, continuous?} <-
           Subs.TopicMatches.locked_publication(id, mode),
         {:ok, history} <- history(registry, fact, publication, domain) do
      {:ok, Enum.map(history, &Map.merge(&1, %{domain: domain, continuous?: continuous?}))}
    else
      {:ok, {:terminated, _, _, _}} = result -> result
      {:error, _} = error -> error
      _ -> {:error, :topic_source_unverified}
    end
  end

  @doc "复核已由收件人读证取得的原 P1 和有序选版，只读当前快照。"
  def read(registry, fact, boundary) do
    fields = [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]
    fields = if is_nil(fact.private_boundary), do: fields, else: [:private_boundary | fields]
    domain = %{boundary: boundary}

    with true <- Repo.in_transaction?(),
         %Event{id: id} <-
           Repo.get_by(Event,
             type: "post_first_visible",
             business_key: Jason.encode!([fact.occurrence_ref])
           ),
         {:ok, publication} <- EventHub.source_event(registry, id, :post_first_visible, 1),
         true <- Map.delete(publication.payload, :recovery_deadline) == Map.take(fact, fields),
         true <- publication.meta.operation_ref == fact.operation_ref,
         true <- publication.meta.suboperation_ref == fact.suboperation_ref,
         true <- publication.meta.occurred_at == fact.occurred_at,
         true <- is_nil(publication.meta.causation_id),
         {:ok, history} <- history(registry, fact, publication, domain) do
      {:ok, Enum.map(history, &Map.put(&1, :domain, domain))}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  @doc "范围终止后只核验原发生，不读取新绑定的正文或当前选版。"
  def terminated_origin(registry, publication, fact, domain, saved) do
    operation =
      if saved.topic_revision == 1, do: fact.selection_operation_ref, else: saved.operation_ref

    with %ArticleEvent{} = selection <-
           Repo.get_by(ArticleEvent,
             article_id: fact.target_ref,
             type: :publish,
             operation_ref: operation,
             after_snapshot_id: saved.selection_ref
           ),
         {:ok, origin} <-
           version(registry, selection, saved.topic_revision, publication, fact, domain),
         true <-
           saved.topic_evidence["versions"] ==
             Map.new(origin.versions, fn {key, value} -> {to_string(key), value} end) do
      {:ok, origin}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp history(registry, fact, publication, domain) do
    selections =
      Repo.all(
        from(e in ArticleEvent,
          join: first in ArticleEvent,
          on:
            first.article_id == e.article_id and first.type == :publish and
              first.operation_ref == ^fact.selection_operation_ref and
              first.after_snapshot_id == ^fact.selection_ref and
              first.source_community_id == ^fact.community_id,
          where:
            e.article_id == ^fact.target_ref and e.type == :publish and
              e.sequence >= first.sequence,
          order_by: e.sequence,
          limit: ^(@limit + 1)
        )
      )

    with true <- length(selections) in 1..@limit,
         {:ok, proofs} <- CMS.read_post_publication_proofs([fact.occurrence_ref]),
         %{current_selection_ref: current} <- proofs[fact.occurrence_ref],
         true <- List.last(selections).after_snapshot_id == current do
      versions(registry, selections, publication, fact, domain)
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp versions(registry, selections, publication, fact, domain) do
    Enum.reduce_while(Enum.with_index(selections, 1), {:ok, []}, fn {selection, revision},
                                                                    {:ok, acc} ->
      case version(registry, selection, revision, publication, fact, domain) do
        {:ok, version} -> {:cont, {:ok, [version | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
      error -> error
    end
  end

  defp version(registry, selection, revision, publication, fact, domain) do
    key = Jason.encode!([fact.occurrence_ref, selection.sequence])

    with %Event{id: id} <-
           Repo.get_by(Event, type: "subs_post_topic_selection", business_key: key),
         {:ok, event} <- EventHub.source_event(registry, id, :subs_post_topic_selection, 1),
         payload = event.payload,
         true <-
           payload.publication_ref == fact.occurrence_ref and
             payload.sequence == selection.sequence,
         true <-
           payload.selection_ref == selection.after_snapshot_id and
             payload.target_ref == fact.target_ref,
         true <-
           payload.community_ref == fact.community_ref and payload.scope_ref == fact.scope_ref,
         true <- payload.boundary in fact.rule_boundary..domain.boundary,
         true <- revision > 1 or payload.boundary == fact.rule_boundary,
         true <- private_boundary_valid?(fact, payload, revision),
         true <- event.meta.operation_ref == selection.operation_ref,
         true <- event.meta.suboperation_ref == to_string(fact.scope_ref),
         true <- DateTime.compare(event.meta.occurred_at, selection.occurred_at) == :eq do
      origin = if revision == 1, do: publication, else: event
      occurrence = if revision == 1, do: fact.occurrence_ref, else: event.id

      source =
        if revision == 1 do
          fact
        else
          fact
          |> Map.merge(%{
            selection_ref: payload.selection_ref,
            occurrence_ref: occurrence,
            operation_ref: origin.meta.operation_ref,
            occurred_at: origin.meta.occurred_at,
            rule_boundary: payload.boundary,
            private_boundary: payload[:private_boundary]
          })
        end

      {:ok,
       %{
         root: origin,
         fact: source,
         revision: revision,
         publication_ref: fact.occurrence_ref,
         versions: Map.take(payload, [:article_revision, :binding_revision, :resource_revision])
       }}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp private_boundary_valid?(fact, payload, revision) do
    case {Map.get(fact, :private_boundary), payload[:private_boundary]} do
      {nil, nil} ->
        true

      {original, current} when is_integer(original) and is_integer(current) ->
        current >= original and (revision > 1 or current == original)

      _ ->
        false
    end
  end

  @doc "同一条件的首个有效连续后缀；缺证、迟到与失配均交给规则契约处理。"
  def decide(row, versions) do
    facts =
      Enum.map(versions, fn {version, outcome, coverage} ->
        fact = version.fact

        %{
          revision: version.revision,
          boundary: fact.rule_boundary,
          community: fact.community_ref,
          scope: fact.scope_ref,
          recipient: row.recipient_id,
          condition: row.condition_id,
          target: fact.target_ref,
          author: fact.author_id,
          period: row.active_period,
          occurrence: fact.occurrence_ref,
          occurred_at: fact.occurred_at,
          outcome: outcome,
          coverage: coverage,
          authorization: Subs.TopicMembership.status(row, fact),
          trigger?: true
        }
      end)

    current = List.last(facts)

    rule = %{
      community: current.community,
      scope: current.scope,
      recipient: row.recipient_id,
      condition: row.condition_id,
      period: row.active_period,
      start: row.condition_start,
      inbox_start: row.channel_start,
      authorization: :eligible,
      field_status: Subs.TopicRules.field_status(row.topic_query)
    }

    Subs.TopicRules.decide(rule, current, facts)
  end
end
