defmodule GroupherServer.Subs.TopicScan do
  @moduledoc """
  受控快照中的话题首次扫描与本人规则重查。

      P1 / 原规则变更 -> 有界分页 -> 单条 Match 或撤权工作
  """
  use GroupherServer.EventHub, key: :controlled_topic_scan, isolated: true

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias Subs.Model.Match
  alias EventHub.Meta

  event(:subs_post_topic_scan_page,
    required: [:origin_id, :cursor],
    identity: [:origin_id, :cursor],
    compare: [],
    validator: :valid_page?,
    require_suboperation: true
  )

  event(:subs_post_topic_pending_condition,
    required: [:origin_id, :cursor],
    identity: [:origin_id, :cursor],
    compare: [],
    validator: :valid_page?,
    require_suboperation: true
  )

  event(:subs_post_topic_recheck_page,
    required: [:origin_id, :cursor],
    identity: [:origin_id, :cursor],
    compare: [],
    validator: :valid_recheck_page?,
    require_suboperation: true
  )

  event(:subs_post_topic_recheck_item,
    required: [:origin_id, :match_event_id],
    identity: [:origin_id, :match_event_id],
    compare: [],
    validator: :valid_item?,
    require_suboperation: true
  )

  event(:subs_post_topic_restore_page,
    required: [:origin_id, :cursor],
    identity: [:origin_id, :cursor],
    compare: [],
    validator: :valid_restore_page?,
    require_suboperation: true
  )

  event(:subs_post_topic_restore_condition,
    required: [:origin_id, :cursor],
    identity: [:origin_id, :cursor],
    compare: [],
    validator: :valid_page?,
    require_suboperation: true
  )

  event(:subs_post_topic_restore_match,
    required: [:origin_id, :match_ref],
    identity: [:origin_id, :match_ref],
    compare: [],
    validator: :valid_restore_match?,
    require_suboperation: true
  )

  listen([
    :subs_post_topic_selection,
    :subs_post_topic_tags,
    :post_first_visible,
    :subs_post_topic_scan_page,
    :subs_post_topic_pending_condition,
    :subs_post_topic_choice_changed,
    :subs_match_recheck_scope,
    :subs_post_topic_recheck_page,
    :subs_post_topic_recheck_item,
    :subs_post_topic_restore_page,
    :subs_post_topic_restore_condition,
    :subs_post_topic_restore_match
  ])

  @doc "恢复仅在原 P1 已登记话题路由且当前作用域开放时登记首页。"
  def register_recovery(
        %{post_topics: true} = registry,
        recovery,
        %{"listeners" => %{"controlled_topic_scan" => _}}
      ) do
    continue(registry, recovery, :subs_post_topic_restore_page, "first")
  end

  def register_recovery(_, _, _), do: {:ok, :disabled}

  @doc false
  def valid_restore_page?(%{origin_id: id, cursor: "first"}), do: uuid?(id)
  def valid_restore_page?(payload), do: valid_page?(payload)

  @doc false
  def valid_restore_match?(%{origin_id: id, match_ref: ref}), do: uuid?(id) and uuid?(ref)

  @impl true
  def handle(event, _) do
    with {:ok, registry} <- EventHub.live_registry(:post_subscriptions),
         {:ok, _} <- dispatch(registry, event) do
      {:ok, :completed}
    else
      {:error, :post_recovery_expired = reason} -> {:error, {:failed, reason}}
      {:error, reason} -> {:error, {:retry, reason}}
    end
  end

  defp dispatch(registry, %{type: type} = root)
       when type in [:subs_post_topic_selection, :subs_post_topic_tags] do
    scan(registry, root, 0)
  end

  defp dispatch(registry, %{type: :post_first_visible} = root) do
    case Subs.TopicHistory.selection_registered?(root.payload.occurrence_ref) do
      true -> {:ok, :selection_owned}
      false -> scan(registry, root, 0)
    end
  end

  defp dispatch(registry, %{type: :subs_post_topic_scan_page} = page) do
    with {:ok, root} <- scan_origin(registry, page) do
      scan(registry, root, page.payload.cursor)
    end
  end

  defp dispatch(registry, %{type: :subs_post_topic_pending_condition} = item) do
    with {:ok, root} <- scan_origin(registry, item) do
      case Subs.TopicMatches.claim_one(registry, root.id, item.payload.cursor) do
        {:error, :post_scan_terminated} -> {:ok, :terminated}
        result -> result
      end
    end
  end

  defp dispatch(registry, %{type: :subs_match_recheck_scope, payload: scope} = root) do
    if scope.scope_type in ["member", "module", "binding"] do
      recheck(registry, root, nil)
    else
      {:ok, :outside}
    end
  end

  defp dispatch(registry, %{type: :subs_post_topic_choice_changed} = root) do
    recheck(registry, root, nil)
  end

  defp dispatch(registry, %{type: :subs_post_topic_recheck_page} = page) do
    with {:ok, root} <- recheck_origin(registry, page, page.payload.cursor) do
      recheck(registry, root, page.payload.cursor)
    end
  end

  defp dispatch(registry, %{type: :subs_post_topic_recheck_item} = item) do
    with {:ok, root} <- recheck_origin(registry, item, item.payload.match_event_id),
         {:ok, event} <-
           EventHub.source_event(
             registry,
             item.payload.match_event_id,
             :subs_post_topic_matched,
             1
           ),
         true <- Subs.TopicMatches.recheck_target?(root.payload, event.payload.match_ref) do
      case root.type do
        type when type in [:subs_post_topic_selection, :subs_post_topic_tags] ->
          Subs.TopicInbox.reconcile_in_transaction(registry, event.id)

        type when type in [:subs_post_topic_choice_changed, :subs_match_recheck_scope] ->
          Subs.TopicInbox.recheck_in_transaction(registry, event.id)
      end
    else
      _ -> {:error, :topic_recheck_unverified}
    end
  end

  defp dispatch(registry, %{type: :subs_post_topic_restore_page} = event) do
    restore_scan(registry, event, :page)
  end

  defp dispatch(registry, %{type: :subs_post_topic_restore_condition} = event) do
    restore_scan(registry, event, :condition)
  end

  defp dispatch(registry, %{type: :subs_post_topic_restore_match, payload: payload} = event) do
    with {:ok, recovery} <- original(registry, event, :subs_post_restored, payload.match_ref),
         {:ok, root, fact, domain} <-
           CMS.recover_post_topic_source(registry, recovery),
         %Match{authorization_type: :public_post_topic, source_event_id: source_id} = match <-
           Repo.get(Match, payload.match_ref),
         true <-
           source_id == root.id or
             ((match.topic_revision > 1 or match.topic_evidence["coverage"] == "tag_history") and
                match.topic_evidence["publication_ref"] == fact.occurrence_ref),
         {:ok, _} <- Subs.TopicInbox.recover_in_transaction(fact, domain, match) do
      CMS.verify_post_subscription_recovery_deadline(root)
    else
      {:ok, :stale} -> {:ok, :stale}
      {:error, _} = error -> error
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp restore_scan(registry, %{payload: payload} = event, mode) do
    cursor = if payload.cursor == "first", do: 0, else: payload.cursor

    with {:ok, recovery} <- original(registry, event, :subs_post_restored, payload.cursor),
         {:ok, root, fact, domain} <-
           CMS.recover_post_topic_source(registry, recovery),
         {:ok, page} <-
           Subs.TopicMatches.recovery_claim(registry, root, fact, domain, cursor, mode),
         {:ok, _} <- queue_restore(registry, recovery, page.claims, mode),
         {:ok, _} <- continue(registry, recovery, :subs_post_topic_restore_page, page.next) do
      CMS.verify_post_subscription_recovery_deadline(root)
    else
      false -> {:error, :topic_source_unverified}
      other -> other
    end
  end

  defp queue_restore(registry, recovery, claims, mode) do
    Enum.reduce_while(claims, {:ok, :registered}, fn claim, result ->
      case restore_item(registry, recovery, claim, mode) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp restore_item(registry, recovery, {_, %Match{match_ref: ref}}, _) do
    payload = %{origin_id: recovery.id, match_ref: ref}
    persist(registry, recovery, :subs_post_topic_restore_match, payload, ref)
  end

  defp restore_item(registry, recovery, {condition, :pending}, :page) do
    continue(registry, recovery, :subs_post_topic_restore_condition, condition)
  end

  defp restore_item(_, _, {_, :pending}, :condition), do: {:error, :topic_source_unverified}
  defp restore_item(_, _, _, _), do: {:ok, :skipped}

  defp scan(registry, root, cursor) do
    case Subs.TopicMatches.claim_page(registry, root.id, cursor) do
      {:ok, %{claims: claims, next: next}} ->
        with {:ok, _} <- queue_pending(registry, root, claims),
             {:ok, _} <- queue_existing(registry, root, claims) do
          continue(registry, root, :subs_post_topic_scan_page, next)
        end

      {:error, :post_scan_terminated} ->
        {:ok, :terminated}

      {:error, _} = error ->
        error
    end
  end

  defp queue_existing(registry, %{type: type} = root, claims)
       when type in [:subs_post_topic_selection, :subs_post_topic_tags] do
    with {:ok, items} <- Subs.TopicMatches.existing_rechecks(root.payload, Map.keys(claims)) do
      persist_items(registry, root, items)
    end
  end

  defp queue_existing(_, _, _), do: {:ok, :unchanged}

  defp recheck_origin(registry, item, key) do
    type =
      case Repo.get(EventHub.Model.Event, item.payload.origin_id) do
        %{type: "subs_post_topic_selection"} -> :subs_post_topic_selection
        %{type: "subs_post_topic_tags"} -> :subs_post_topic_tags
        %{type: "subs_match_recheck_scope"} -> :subs_match_recheck_scope
        _ -> :subs_post_topic_choice_changed
      end

    original(registry, item, type, key)
  end

  defp queue_pending(registry, root, claims) do
    claims
    |> Enum.filter(fn {_, status} -> status == :pending end)
    |> Enum.reduce_while({:ok, :registered}, fn {condition, _}, _ ->
      payload = %{origin_id: root.id, cursor: condition}

      case persist(registry, root, :subs_post_topic_pending_condition, payload, condition) do
        {:ok, _} -> {:cont, {:ok, :registered}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp recheck(registry, root, cursor) do
    with {:ok, %{items: items, next: next}} <-
           Subs.TopicMatches.recheck_page(registry, root.id, cursor),
         true <- Enum.all?(items, &uuid?(&1.event_id)),
         {:ok, _} <- persist_items(registry, root, items) do
      continue(registry, root, :subs_post_topic_recheck_page, next)
    else
      false -> {:error, :topic_recheck_unverified}
      {:error, _} = error -> error
    end
  end

  defp persist_items(registry, root, items) do
    Enum.reduce_while(items, {:ok, :registered}, fn item, _ ->
      payload = %{origin_id: root.id, match_event_id: item.event_id}

      case persist(registry, root, :subs_post_topic_recheck_item, payload, item.event_id) do
        {:ok, _} -> {:cont, {:ok, :registered}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp continue(_, _, _, nil), do: {:ok, :finished}

  defp continue(registry, root, type, cursor) do
    persist(registry, root, type, %{origin_id: root.id, cursor: cursor}, cursor)
  end

  defp scan_origin(registry, child) do
    case Repo.get(EventHub.Model.Event, child.payload.origin_id) do
      %{type: "subs_post_topic_selection"} ->
        original(registry, child, :subs_post_topic_selection, child.payload.cursor)

      %{type: "subs_post_topic_tags"} ->
        original(registry, child, :subs_post_topic_tags, child.payload.cursor)

      _ ->
        original(registry, child, :post_first_visible, child.payload.cursor)
    end
  end

  defp original(registry, event, type, key) do
    with {:ok, root} <- EventHub.source_event(registry, event.payload.origin_id, type, 1),
         true <- event.meta == metadata(root, key) do
      {:ok, root}
    else
      _ -> {:error, :topic_source_unverified}
    end
  end

  defp persist(registry, root, type, payload, key) do
    EventHub.persist(registry, type, 1, payload, metadata(root, key))
  end

  defp metadata(root, key) do
    %Meta{
      operation_ref: root.meta.operation_ref,
      suboperation_ref: to_string(key),
      causation_id: root.id,
      occurred_at: root.meta.occurred_at
    }
  end

  @doc false
  def valid_page?(%{origin_id: id, cursor: cursor}) do
    uuid?(id) and is_integer(cursor) and cursor > 0
  end

  @doc false
  def valid_recheck_page?(%{origin_id: id, cursor: cursor}), do: uuid?(id) and uuid?(cursor)

  @doc false
  def valid_item?(%{origin_id: id, match_event_id: event}), do: uuid?(id) and uuid?(event)

  defp uuid?(value), do: is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}
end
