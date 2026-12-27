defmodule GroupherServer.Subs.ResourceEvents do
  @moduledoc """
  仅在隔离事务中处理原评论首次可见，按原条件逐页登记 Match。

      CMS 原发生 -> 原边界 -> 条件页 -> 站内依据
  """
  use GroupherServer.EventHub, key: :isolated_subs_resource, isolated: true, test_only: true

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias Subs.Model.Match

  @scope [
    :origin_ref,
    :community_ref,
    :target_ref,
    :scope_ref,
    :boundary,
    :generation,
    :enabled_from
  ]

  event(:subs_post_resource_scan,
    required: @scope ++ [:cursor],
    identity: [:origin_ref, :cursor],
    compare: @scope -- [:origin_ref],
    validator: :valid_scan?,
    require_suboperation: true
  )

  event(:subs_post_resource_matched,
    required: [:match_ref, :source_ref],
    identity: [:match_ref],
    compare: [:source_ref],
    validator: :valid_match?,
    require_suboperation: true
  )

  listen([:subs_post_resource_scan, :subs_post_resource_matched])

  @doc "独立装配资源监听器，原发生仍由 CMS 维护。"
  def registry! do
    EventHub.assemble_isolated!(
      [__MODULE__],
      [isolated_subs_resource: :runner],
      [],
      %{instance: "meh-08", build: "resource-v1"}
    )
  end

  @doc "首次可见事务内只登记一个范围扫描，原评论身份与域边界不可替换。"
  def register(%EventHub.Event{type: :post_comment_opened} = source, instance, domain) do
    payload = %{
      origin_ref: source.id,
      community_ref: instance.community_ref,
      target_ref: instance.article_id,
      scope_ref: instance.id,
      boundary: domain.boundary,
      generation: domain.post_generation,
      enabled_from: domain.post_enabled_from_boundary,
      cursor: "first"
    }

    scan(payload, source.meta, source.id)
  end

  @doc false
  def valid_scan?(payload) do
    uuid?(payload.origin_ref) and uuid?(payload.target_ref) and
      is_binary(payload.community_ref) and String.trim(payload.community_ref) != "" and
      is_integer(payload.scope_ref) and payload.scope_ref > 0 and
      is_integer(payload.generation) and payload.generation > 0 and
      is_integer(payload.enabled_from) and payload.enabled_from >= 0 and
      is_integer(payload.boundary) and payload.boundary >= payload.enabled_from and
      match?({:ok, _}, cursor(payload.cursor))
  end

  @doc false
  def valid_match?(payload), do: uuid?(payload.match_ref) and uuid?(payload.source_ref)

  defp uuid?(value), do: is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}

  defp cursor("first"), do: {:ok, 0}

  defp cursor(text) when is_binary(text) do
    case Integer.parse(text) do
      {id, ""} when id > 0 ->
        if text == Integer.to_string(id), do: {:ok, id}, else: {:error, :invalid_cursor}

      _ ->
        {:error, :invalid_cursor}
    end
  end

  defp cursor(_), do: {:error, :invalid_cursor}

  @doc false
  @impl true
  def handle(event, _) do
    if Subs.Config.resource_enabled?() and Repo.in_transaction?() do
      case apply_event(event) do
        {:ok, _} ->
          {:ok, :completed}

        {:error, reason} when reason in [:match_conflict, :event_conflict, :invalid_source] ->
          {:error, {:failed, reason}}

        {:error, reason} ->
          {:error, {:retry, reason}}
      end
    else
      {:error, {:failed, :subs_disabled}}
    end
  end

  defp apply_event(%{type: :subs_post_resource_scan} = event) do
    with {:ok, source} <- original(event),
         {:ok, :public, fact, domain} <- CMS.locked_post_comment_subscription(source),
         {:ok, after_id} <- cursor(event.payload.cursor),
         {:ok, next} <- Subs.Persist.ResourceMatches.claim_page(fact, domain, source.id, after_id) do
      if next do
        scan(%{event.payload | cursor: Integer.to_string(next)}, event.meta, event.id)
      else
        {:ok, :finished}
      end
    else
      {:ok, :closed, _, _} -> {:ok, :closed}
      {:ok, :hidden, _, _} -> {:error, :temporarily_hidden}
      {:error, _} = error -> error
    end
  end

  defp apply_event(%{type: :subs_post_resource_matched, payload: payload, meta: meta}) do
    with %Match{authorization_type: :public_post_resource} = match <-
           Repo.get(Match, payload.match_ref),
         true <- match.source_event_id == payload.source_ref and meta == match_meta(match),
         {:ok, _} <- deliver(match) do
      {:ok, :completed}
    else
      {:error, _} = error -> error
      _ -> {:error, :match_conflict}
    end
  end

  defp original(%{payload: %{cursor: "first"}} = source), do: {:ok, source}

  defp original(%{payload: payload, meta: meta}) do
    with {:ok, source} <- root(payload.origin_ref),
         true <- Map.take(source.payload, @scope) == Map.take(payload, @scope),
         true <-
           meta.operation_ref == source.meta.operation_ref and
             meta.occurred_at == source.meta.occurred_at and
             meta.suboperation_ref == payload.cursor do
      {:ok, source}
    else
      false -> {:error, :invalid_source}
      {:error, _} = error -> error
    end
  end

  defp root(origin_ref) do
    case Repo.get_by(EventHub.Model.Event,
           type: "subs_post_resource_scan",
           business_key: Jason.encode!([origin_ref, "first"])
         ) do
      nil -> {:error, :resource_unverified}
      event -> EventHub.source_event(registry!(), event.id, :subs_post_resource_scan, 1)
    end
  end

  @doc "原直接通知只合并本次评论、收件人及原范围已登记的订阅依据。"
  def evidence(data, meta) do
    if Subs.Config.resource_enabled?() and data.role == "comment" and
         data.occurrence_ref == Integer.to_string(data.comment_id) do
      query =
        from(m in Match,
          where: m.authorization_type == :public_post_resource and m.scope_ref == ^data.scope_ref,
          where: m.recipient_id == ^data.recipient_id and m.operation_ref == ^meta.operation_ref,
          where: m.resource_occurrence == ^data.occurrence_ref
        )

      case Repo.one(query) do
        nil -> {:ok, %{}}
        match -> evidence_for(match)
      end
    else
      {:ok, %{}}
    end
  end

  defp evidence_for(match) do
    with {:ok, _state, _fact, eligibility} <- verified(match) do
      {:ok, proof(match, eligibility)}
    end
  end

  @doc "按连续区间给出本次订阅的站内依据。"
  def proof(match, eligibility) do
    eligible = eligibility == :eligible

    reason = %{
      role: :proven,
      authorized: eligible,
      revoked: not eligible,
      inbox: if(eligible, do: {match.channel_generation, match.channel_generation}),
      email: nil
    }

    %{{:subscription, match.match_ref} => reason}
  end

  @doc "原命中、原来源和范围权限均在同一事务核验。"
  def deliver(%Match{authorization_type: :public_post_resource} = match) do
    with {:ok, state, fact, eligibility} <- verified(match) do
      CMS.reconcile_post_comment_subscription(fact, match, state, eligibility)
    end
  end

  def deliver(%Match{}), do: {:error, :match_conflict}

  defp verified(match) do
    with {:ok, source} <-
           EventHub.source_event(registry!(), match.source_event_id, :subs_post_resource_scan, 1),
         {:ok, state, fact, domain} <- CMS.locked_post_comment_subscription(source),
         {:ok, eligibility} <- Subs.Persist.ResourceMatches.verify(match, fact, domain) do
      {:ok, state, fact, eligibility}
    end
  end

  @doc "仅在本页事务中登记首次命中，重放复用同一条凭据。"
  def publish(%Match{authorization_type: :public_post_resource} = match) do
    payload = %{match_ref: match.match_ref, source_ref: match.source_event_id}
    EventHub.persist(registry!(), :subs_post_resource_matched, 1, payload, match_meta(match))
  end

  defp match_meta(match) do
    %EventHub.Meta{
      operation_ref: match.operation_ref,
      occurred_at: match.occurred_at,
      suboperation_ref: match.match_ref,
      causation_id: match.source_event_id
    }
  end

  defp scan(payload, meta, parent) do
    next = %EventHub.Meta{
      operation_ref: meta.operation_ref,
      occurred_at: meta.occurred_at,
      suboperation_ref: payload.cursor,
      causation_id: parent
    }

    EventHub.persist(registry!(), :subs_post_resource_scan, 1, payload, next)
  end
end
