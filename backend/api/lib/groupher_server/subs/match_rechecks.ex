defmodule GroupherServer.Subs.MatchRechecks do
  @moduledoc """
  受控装配中的主动撤权。原命令只登记重查，监听器按原事实复核并撤销单条依据。

      区间或范围终止 -> EventHub -> 原 Match 和 P1 -> 站内撤销
  """
  use GroupherServer.EventHub, key: :isolated_subs_recheck, isolated: true

  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Messaging, Repo, Subs}
  alias CMS.Articles.{PostPublicationJoint, PostPublicationScan}
  alias Subs.Model.Match
  alias Subs.Persist.Matches

  @page_size 4

  event(:subs_match_recheck_scope,
    required: [:change_ref, :scope_type, :scope_ref, :generation],
    identity: [:change_ref, :scope_type, :scope_ref],
    compare: [:generation],
    validator: :valid_scope?,
    require_suboperation: true
  )

  event(:subs_match_recheck_page,
    required: [:scope_event_id, :after_match_ref],
    identity: [:scope_event_id, :after_match_ref],
    compare: [],
    validator: :valid_page?,
    require_suboperation: true
  )

  event(:subs_match_recheck,
    required: [:match_ref, :change_ref, :source_event_id],
    identity: [:match_ref, :change_ref],
    compare: [:source_event_id],
    validator: :valid?,
    require_suboperation: true
  )

  listen([:subs_match_recheck_scope, :subs_match_recheck_page, :subs_match_recheck])

  @doc "成员实例关闭时按原实例重查，重新加入不会恢复旧资格。"
  def member_revoked(id, operation_ref), do: enqueue("member", id, 0, operation_ref)

  @doc "暂停和取消终止原关系的未结资格，恢复不补发。"
  def choice_changed(%{action: action, subscription_id: id, revision: revision}, operation_ref)
      when action in [:pause, :cancel] do
    enqueue("subscription", id, revision, operation_ref)
  end

  def choice_changed(_, _), do: {:ok, :unchanged}

  @doc "模块关闭只定位本次启用期内的原依据。"
  def module_changed(
        %{post_enabled_from_boundary: start} = original,
        %{post_enabled_from_boundary: nil},
        operation_ref
      )
      when is_integer(start) do
    enqueue("module", original.community_ref, original.post_generation, operation_ref)
  end

  def module_changed(_, _, _), do: {:ok, :unchanged}

  @doc "评论隐去或删除只按原评论与逻辑范围登记重查。"
  def comment_changed(id, scope, operation_ref) do
    if Subs.Config.resource_enabled?() do
      enqueue("comment", id, scope, operation_ref)
    else
      {:ok, :disabled}
    end
  end

  @doc "仅重查本次删除的原引用实例，避免同目标新引用继承原理由。"
  def references_removed(ids, operation_ref) do
    if Subs.Config.resource_enabled?() do
      Enum.reduce_while(ids, {:ok, :unchanged}, fn id, _ ->
        case enqueue("reference", id, 0, operation_ref) do
          {:ok, _} -> {:cont, {:ok, :registered}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    else
      {:ok, :disabled}
    end
  end

  @doc "审核变化只登记原目标的范围意图，不依赖直接收件人。"
  def review_changed(article_id, comment_id, operation_ref) do
    if Subs.Config.resource_enabled?() do
      enqueue("resource_review", article_id, comment_id, operation_ref)
    else
      {:ok, :disabled}
    end
  end

  @doc "只按本次关闭的逻辑实例定位，迁回不沿用物理行。"
  def closed_bindings([], _), do: {:ok, :unchanged}

  def closed_bindings([first | _], operation_ref) do
    enqueue("binding", operation_ref, 0, operation_ref, first.closed_at)
  end

  defp enabled? do
    Subs.Config.publication_enabled?()
  end

  defp enqueue(type, ref, generation, operation_ref, time \\ DateTime.utc_now(:second))

  defp enqueue(type, ref, generation, operation_ref, time) do
    if enabled?() do
      payload = %{
        scope_type: type,
        scope_ref: ref,
        generation: generation,
        change_ref: operation_ref
      }

      meta = %EventHub.Meta{
        operation_ref: operation_ref,
        suboperation_ref: type,
        occurred_at: time
      }

      EventHub.persist(
        PostPublicationJoint.registry!(),
        :subs_match_recheck_scope,
        1,
        payload,
        meta
      )
    else
      {:ok, :disabled}
    end
  end

  @doc false
  def valid_scope?(%{
        change_ref: change,
        scope_type: type,
        scope_ref: ref,
        generation: generation
      }) do
    uuid?(change) and is_integer(generation) and generation >= 0 and
      case type do
        "reference" -> uuid?(ref) and generation == 0
        "resource_review" -> uuid?(ref)
        "comment" -> is_integer(ref) and ref > 0 and generation > 0
        "member" -> is_integer(ref) and ref > 0 and generation == 0
        "subscription" -> is_integer(ref) and ref > 0
        "module" -> is_binary(ref) and ref != ""
        "binding" -> ref == change and generation == 0
        _ -> false
      end
  end

  @doc false
  def valid_page?(payload), do: uuid?(payload.scope_event_id) and uuid?(payload.after_match_ref)

  @doc false
  def valid?(payload) do
    uuid?(payload.match_ref) and uuid?(payload.change_ref) and uuid?(payload.source_event_id)
  end

  defp uuid?(ref), do: is_binary(ref) and Ecto.UUID.cast(ref) == {:ok, ref}

  @doc false
  @impl true
  def handle(event, _) do
    if enabled?() and Repo.in_transaction?() do
      dispatch(event)
    else
      {:error, {:failed, :subs_recheck_disabled}}
    end
  end

  defp dispatch(%{type: :subs_match_recheck} = event), do: recheck(event)

  defp dispatch(event) do
    registry = PostPublicationJoint.registry!()

    with {:ok, root, cursor} <- original(registry, event),
         true <- root.meta.suboperation_ref == root.payload.scope_type,
         true <- root.meta.operation_ref == root.payload.change_ref,
         rows <- page(root.payload, cursor),
         {:ok, _} <- persist_page(registry, root, event.id, rows) do
      {:ok, :completed}
    else
      false ->
        {:error, {:failed, :subs_recheck_scope_conflict}}

      {:error, reason} when reason in [:event_conflict, :subs_recheck_scope_conflict] ->
        {:error, {:failed, reason}}

      {:error, reason} ->
        {:error, {:retry, reason}}
    end
  end

  defp original(_, %{type: :subs_match_recheck_scope} = event), do: {:ok, event, nil}

  defp original(registry, %{payload: payload, meta: meta}) do
    with {:ok, root} <-
           EventHub.source_event(registry, payload.scope_event_id, :subs_match_recheck_scope, 1),
         true <- root.meta.operation_ref == meta.operation_ref,
         true <- root.meta.occurred_at == meta.occurred_at,
         true <- meta.suboperation_ref == payload.after_match_ref do
      {:ok, root, payload.after_match_ref}
    else
      false -> {:error, :subs_recheck_scope_conflict}
      {:error, _} = error -> error
    end
  end

  defp page(scope, cursor) do
    scope
    |> scoped()
    |> after_ref(cursor)
    |> order_by([m], m.match_ref)
    |> scope_types()
    |> limit(^(@page_size + 1))
    |> select([m], {m.match_ref, m.source_event_id})
    |> Repo.all()
  end

  defp scope_types(query) do
    supported =
      if Subs.Config.resource_enabled?() do
        [:public_post, :public_post_resource]
      else
        [:public_post]
      end

    where(query, [m], m.authorization_type in ^supported)
  end

  defp scoped(%{scope_type: "resource_review", scope_ref: target, generation: 0}) do
    from(m in Match,
      left_join: e in EventHub.Model.Event,
      on: e.id == m.source_event_id and m.condition_option_type == :post_reference,
      where: m.authorization_type == :public_post_resource,
      where: m.target_ref == ^target or fragment("? ->> 'source_ref' = ?", e.payload, ^target)
    )
  end

  defp scoped(%{scope_type: "resource_review", scope_ref: target, generation: id}) do
    from(m in Match,
      where: m.target_ref == ^target and m.authorization_type == :public_post_resource,
      where: m.resource_occurrence == ^Integer.to_string(id)
    )
  end

  defp scoped(%{scope_type: "reference", scope_ref: id}) do
    from(m in Match,
      where: m.condition_option_type == :post_reference and m.occurrence_ref == ^id
    )
  end

  defp scoped(%{scope_type: "comment", scope_ref: id, generation: scope}) do
    from(m in Match,
      where: m.resource_scope_ref == ^scope and m.resource_occurrence == ^Integer.to_string(id)
    )
  end

  defp scoped(%{scope_type: "member", scope_ref: id}) do
    from(m in Match, where: m.member_id == ^id)
  end

  defp scoped(%{scope_type: "subscription", scope_ref: id, generation: revision}) do
    from(m in Match, where: m.subscription_id == ^id and m.subscription_revision <= ^revision)
  end

  defp scoped(%{scope_type: "module", scope_ref: ref, generation: generation}) do
    from(m in Match, where: m.community_ref == ^ref and m.post_generation == ^generation)
  end

  defp scoped(%{scope_type: "binding", scope_ref: operation}) do
    from(m in Match,
      left_join: e in EventHub.Model.Event,
      on: e.id == m.source_event_id and m.condition_option_type == :post_reference,
      join: instance in CMS.Model.BindingInstance,
      on: instance.close_operation_ref == ^operation,
      where:
        instance.id == m.scope_ref or
          fragment("? ->> 'source_scope' = ?::text", e.payload, instance.id),
      distinct: true
    )
  end

  defp after_ref(query, nil), do: query
  defp after_ref(query, cursor), do: where(query, [m], m.match_ref > ^cursor)

  defp persist_page(registry, root, parent, rows) do
    {items, remaining} = Enum.split(rows, @page_size)

    result =
      Enum.reduce_while(items, {:ok, :registered}, fn {ref, source}, _ ->
        payload = %{match_ref: ref, change_ref: root.payload.change_ref, source_event_id: source}

        case persist(registry, root, parent, ref, :subs_match_recheck, payload) do
          {:ok, _} = result -> {:cont, result}
          {:error, _} = error -> {:halt, error}
        end
      end)

    with {:ok, _} <- result, [_ | _] <- remaining do
      {cursor, _} = List.last(items)
      payload = %{scope_event_id: root.id, after_match_ref: cursor}
      persist(registry, root, parent, cursor, :subs_match_recheck_page, payload)
    else
      [] -> result
      {:error, _} = error -> error
    end
  end

  defp persist(registry, root, parent, ref, type, payload) do
    meta = %EventHub.Meta{
      operation_ref: root.meta.operation_ref,
      suboperation_ref: ref,
      causation_id: parent,
      occurred_at: root.meta.occurred_at
    }

    EventHub.persist(registry, type, 1, payload, meta)
  end

  defp recheck(%{payload: payload, meta: meta}) do
    with %Match{} = match <- Repo.get(Match, payload.match_ref),
         true <-
           meta.operation_ref == payload.change_ref and meta.suboperation_ref == match.match_ref and
             payload.source_event_id == match.source_event_id,
         {:ok, _} <- recheck_match(match) do
      {:ok, :completed}
    else
      false ->
        {:error, {:failed, :match_conflict}}

      {:error, reason} when reason in [:match_conflict, :post_scan_conflict] ->
        {:error, {:failed, reason}}

      {:ok, :eligible} ->
        {:ok, :completed}

      _ ->
        {:error, {:retry, :subs_recheck_source_unavailable}}
    end
  end

  defp recheck_match(%Match{authorization_type: :public_post_resource} = match) do
    Subs.ResourceEvents.deliver(match)
  end

  defp recheck_match(%Match{authorization_type: :public_post} = match) do
    with {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             match.source_event_id,
             :post_first_visible,
             1
           ),
         {:ok, evidence} <- PostPublicationScan.locked_evidence(root),
         {:ok, :terminated} <- verify(match, evidence) do
      withdraw(match, evidence.fact)
    end
  end

  defp recheck_match(%Match{}), do: {:error, :match_conflict}

  defp verify(match, %{fact: fact, status: :terminated}) do
    with {:ok, :verified} <- Matches.verify_origin(match, fact), do: {:ok, :terminated}
  end

  defp verify(match, %{fact: fact, status: status, domain: {:ok, domains}})
       when status in [:public, :unavailable] do
    Matches.verify_delivery(match, fact, Map.fetch!(domains, fact.community_ref))
  end

  defp verify(_, _), do: {:error, :unverified_domain}

  defp withdraw(%{recipient_id: id}, %{author_id: id}), do: {:ok, :self_authored}

  defp withdraw(match, fact) do
    event = %{
      recipient_id: match.recipient_id,
      actor_id: fact.author_id,
      scope: {:binding, fact.scope_ref},
      occurred_at: fact.occurred_at,
      target_ref: fact.target_ref,
      source: {:publication, fact.occurrence_ref, %{}},
      proof: :subscription_withdrawn
    }

    Messaging.withdraw_isolated_post_subscription_in_transaction(event, match.match_ref)
  end
end
