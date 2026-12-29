defmodule GroupherServer.Subs.TopicEvents do
  @moduledoc """
  话题 Match 交接。只登记不可变身份，投影由 TopicInbox 负责。

      首次 Match -> TopicEvents -> EventHub 交接
  """
  use GroupherServer.EventHub

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Model.{ArticleEvent, PostPublication}
  alias EventHub.Meta
  alias Subs.Model.Match

  @payload [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref]

  @selection ~w(publication_ref selection_ref target_ref scope_ref community_ref sequence
                article_revision binding_revision resource_revision boundary)a

  event(:subs_post_topic_selection,
    required: @selection,
    optional: [:private_boundary],
    identity: [:publication_ref, :sequence],
    compare: (@selection -- [:publication_ref, :sequence]) ++ [:private_boundary],
    validator: :valid_selection?,
    require_suboperation: true
  )

  @tags ~w(publication_ref revision scope_ref target_ref community_ref selection_ref boundary
           post_generation actor_id tag_digest)a

  event(:subs_post_topic_tags,
    required: @tags,
    optional: [:private_boundary],
    identity: [:publication_ref, :revision],
    compare: (@tags -- [:publication_ref, :revision]) ++ [:private_boundary],
    validator: :valid_tags?,
    require_suboperation: true
  )

  @doc "由标签写入事务按原发布和绑定修订登记逐目标变化。"
  def tags_changed_in_transaction(%PostPublication{} = fact, %{type: "tags"} = row) do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, %{post_topics: true} = registry} ->
        with true <- Repo.in_transaction?(),
             true <- row.instance_id == fact.scope_ref,
             true <- row.post_generation == fact.post_generation,
             true <- row.rule_boundary >= fact.rule_boundary,
             true <- private_boundary_valid?(fact, row),
             {:ok, %{domain: domain}} <- boundary(fact),
             true <- row.rule_boundary == domain.boundary do
          payload = tags_payload(fact, row)

          meta = %Meta{
            operation_ref: row.operation_ref,
            suboperation_ref: to_string(fact.scope_ref),
            occurred_at: row.occurred_at
          }

          EventHub.persist(registry, :subs_post_topic_tags, 1, payload, meta)
        else
          _ -> {:error, :topic_source_unverified}
        end

      _ ->
        {:ok, :disabled}
    end
  end

  @doc "从同一绑定的权威行重新构造事件凭据。"
  def tags_payload(fact, row) do
    digest =
      row.tags
      |> Enum.sort_by(& &1["id"])
      |> :erlang.term_to_binary([:deterministic])
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)

    payload = %{
      publication_ref: fact.occurrence_ref,
      revision: row.revision,
      scope_ref: row.instance_id,
      target_ref: fact.target_ref,
      community_ref: fact.community_ref,
      selection_ref: row.snapshot_id,
      boundary: row.rule_boundary,
      post_generation: row.post_generation,
      actor_id: row.actor_id,
      tag_digest: digest
    }

    if is_nil(row.private_boundary) do
      payload
    else
      Map.put(payload, :private_boundary, row.private_boundary)
    end
  end

  @doc false
  def valid_tags?(payload) do
    Enum.all?(
      [payload.publication_ref, payload.target_ref, payload.selection_ref],
      &(Ecto.UUID.cast(&1) == {:ok, &1})
    ) and
      Enum.all?(
        [payload.scope_ref, payload.actor_id, payload.post_generation],
        &(is_integer(&1) and &1 > 0)
      ) and
      is_integer(payload.revision) and payload.revision > 1 and
      is_integer(payload.boundary) and payload.boundary >= 0 and
      is_binary(payload.community_ref) and payload.community_ref != "" and
      match?(<<_::binary-size(64)>>, payload.tag_digest) and
      (is_nil(payload[:private_boundary]) or
         (is_integer(payload.private_boundary) and payload.private_boundary > 0))
  end

  @doc "在正式选版事务内冻结原范围、边界和三维修订，重建索引不产生选版。"
  def selection_changed_in_transaction(
        %PostPublication{} = fact,
        %ArticleEvent{} = selection,
        operation,
        revision
      ) do
    case EventHub.live_registry(:post_subscriptions) do
      {:ok, %{post_topics: true} = registry} ->
        capture(registry, fact, selection, operation, revision)

      _ ->
        {:ok, :disabled}
    end
  end

  defp capture(registry, fact, selection, operation, revision) do
    with true <- Repo.in_transaction?(),
         true <- selection.type == :publish and selection.article_id == fact.target_ref,
         true <- selection.operation_ref == operation,
         true <- private_boundary_valid?(fact, revision),
         {:ok, %{domain: %{boundary: boundary}}} <- boundary(fact),
         true <-
           revision.community_ref == fact.community_ref and revision.scope_ref == fact.scope_ref,
         true <-
           revision.article_id == fact.target_ref and revision.thread == :post and
             revision.type == :article do
      payload =
        revision
        |> Map.take([:article_revision, :binding_revision, :resource_revision])
        |> Map.merge(%{
          publication_ref: fact.occurrence_ref,
          selection_ref: selection.after_snapshot_id,
          target_ref: fact.target_ref,
          scope_ref: fact.scope_ref,
          community_ref: fact.community_ref,
          sequence: selection.sequence,
          boundary: boundary
        })

      payload =
        case Map.get(revision, :private_boundary) do
          nil -> payload
          boundary -> Map.put(payload, :private_boundary, boundary)
        end

      meta = %Meta{
        operation_ref: operation,
        suboperation_ref: to_string(fact.scope_ref),
        occurred_at: selection.occurred_at
      }

      EventHub.persist(registry, :subs_post_topic_selection, 1, payload, meta)
    else
      {:error, _} = error -> error
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp private_boundary_valid?(fact, revision) do
    case {Map.get(fact, :private_boundary), Map.get(revision, :private_boundary)} do
      {nil, nil} ->
        true

      {original, current} when is_integer(original) and original > 0 and is_integer(current) ->
        current >= original

      _ ->
        false
    end
  end

  defp boundary(fact) do
    with {:ok, domains} <- Subs.Query.boundaries([fact.community_ref]),
         {:ok, domain} <- Map.fetch(domains, fact.community_ref),
         true <- domain.post_generation == fact.post_generation do
      {:ok, %{domain: domain}}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  @doc false
  def valid_selection?(payload) do
    Enum.all?(
      [payload.publication_ref, payload.selection_ref, payload.target_ref],
      &(Ecto.UUID.cast(&1) == {:ok, &1})
    ) and
      Enum.all?(
        [
          payload.scope_ref,
          payload.sequence,
          payload.article_revision,
          payload.binding_revision,
          payload.resource_revision
        ],
        &(is_integer(&1) and &1 > 0)
      ) and
      (is_nil(payload[:private_boundary]) or
         (is_integer(payload.private_boundary) and payload.private_boundary > 0)) and
      payload.resource_revision == payload.article_revision and
      is_integer(payload.boundary) and payload.boundary >= 0 and
      is_binary(payload.community_ref) and payload.community_ref != ""
  end

  event(:subs_post_topic_matched,
    required: [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    identity: [:match_ref],
    compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    validator: :valid?,
    require_suboperation: true
  )

  event(:subs_post_topic_choice_changed,
    required: [:community_ref, :recipient_id, :subscription_id, :condition_id, :boundary, :action],
    identity: [:condition_id, :boundary],
    compare: [:community_ref, :recipient_id, :subscription_id, :action],
    validator: :valid_choice?,
    require_suboperation: true
  )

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
        [__MODULE__],
        [],
        [
          subs_post_topic_selection: "isolated selection evidence only",
          subs_post_topic_tags: "isolated tag evidence only",
          subs_post_topic_matched: "isolated topic evidence only",
          subs_post_topic_choice_changed: "isolated topic recheck evidence only"
        ],
        [],
        %{instance: "meh-09", build: "topic-v1"}
      )
    end
  else
    defp fixture_registry!, do: raise(ArgumentError, "controlled topic snapshot unavailable")
  end

  @doc "本人变更与原话题重查范围在同一事务登记。"
  def choice_changed(action, community, recipient, result, operation)

  def choice_changed(action, community, recipient, result, operation)
      when action in [:pause, :resume, :cancel] do
    payload =
      result
      |> Map.take([:subscription_id, :condition_id, :boundary])
      |> Map.merge(%{
        community_ref: community,
        recipient_id: recipient,
        action: to_string(action)
      })

    meta = %Meta{
      operation_ref: operation,
      suboperation_ref: to_string(payload.condition_id),
      occurred_at: DateTime.utc_now(:second)
    }

    if Subs.Config.topics_enabled?() do
      registry =
        case EventHub.live_registry(:post_subscriptions) do
          {:ok, %{post_topics: true} = live} ->
            live

          _ ->
            Application.get_env(:groupher_server, :isolated_topic_recheck_registry) || registry!()
        end

      EventHub.persist(registry, :subs_post_topic_choice_changed, 1, payload, meta)
    else
      {:ok, :unchanged}
    end
  end

  def choice_changed(_, _, _, _, _), do: {:ok, :unchanged}

  @doc false
  def valid_choice?(payload) do
    is_binary(payload.community_ref) and payload.community_ref != "" and
      payload.action in ["pause", "resume", "cancel"] and
      Enum.all?(
        [payload.recipient_id, payload.subscription_id, payload.condition_id, payload.boundary],
        &(is_integer(&1) and &1 > 0)
      )
  end

  @doc "同事务登记本次首次命中的不可变交接身份。"
  def publish(registry, %Match{authorization_type: :public_post_topic} = record) do
    with {:ok, _} <-
           EventHub.persist(
             registry,
             :subs_post_topic_matched,
             1,
             Map.take(record, @payload),
             metadata(record)
           ) do
      {:ok, record}
    end
  end

  @doc "交接负载与不可变 Match 身份必须完全一致。"
  def valid_record?(event, record) do
    event.payload == Map.take(record, @payload) and event.meta == metadata(record)
  end

  @doc "核对批量读出的原话题事件存储值及业务身份。"
  def valid_stored_record?(event, record) do
    payload = Map.new(@payload, &{Atom.to_string(&1), Map.fetch!(record, &1)})
    meta = metadata(record)
    keys = [:operation_ref, :suboperation_ref, :causation_id]

    event.type == "subs_post_topic_matched" and event.payload_version == 1 and
      event.payload == payload and event.business_key == Jason.encode!([record.match_ref]) and
      Map.take(event, keys) == Map.take(meta, keys) and
      DateTime.compare(event.occurred_at, meta.occurred_at) == :eq
  end

  defp metadata(record) do
    %Meta{
      operation_ref: record.operation_ref,
      suboperation_ref: record.match_ref,
      causation_id: record.source_event_id,
      occurred_at: record.occurred_at
    }
  end

  @doc false
  def valid?(payload), do: Subs.MatchEvents.valid?(payload)
end
