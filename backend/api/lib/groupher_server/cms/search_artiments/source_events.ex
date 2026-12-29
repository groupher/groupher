defmodule GroupherServer.CMS.SearchArtiments.SourceEvents do
  @moduledoc """
  文章与评论来源事件契约，原始修订与分页身份均由命令事务确定。

      目标修订 -> 持久事件 -> 原实例有界投影
  """

  @threads ~w(post blog changelog doc)
  use GroupherServer.EventHub, key: :artiment_search

  alias GroupherServer.{CMS, EventHub}
  alias CMS.SearchArtiments.RevisionProjection

  @revisions [:article_revision, :binding_revision, :resource_revision]
  @identity [:article_id, :scope_ref, :resource_ref, :target_type, :thread]

  event(:artiment_search_source,
    required: @identity ++ @revisions ++ [:phase],
    identity: @identity ++ @revisions,
    compare: [:phase],
    validator: :valid_payload?,
    require_suboperation: true
  )

  event(:artiment_search_page,
    required: [:source_event_id, :after_ref],
    identity: [:source_event_id, :after_ref],
    compare: [],
    validator: :valid_page?,
    require_suboperation: true
  )

  event(:artiment_search_module,
    required: [:community_id, :operation_ref, :type, :thread, :enabled, :after_scope],
    identity: [:community_id, :operation_ref, :type, :thread, :after_scope],
    compare: [:enabled],
    validator: :valid_module?,
    require_suboperation: true
  )

  listen([:artiment_search_source, :artiment_search_page, :artiment_search_module])

  @doc false
  def payload(row) do
    row
    |> Map.take([:article_id, :scope_ref, :resource_ref | @revisions])
    |> Map.put(:thread, Atom.to_string(row.thread))
    |> Map.put(:target_type, Atom.to_string(row.type))
    |> Map.put(:phase, if(is_nil(row.close_operation_ref), do: "current", else: "closed"))
  end

  @doc false
  def valid_payload?(payload) do
    payload.thread in @threads and uuid?(payload.article_id) and
      Enum.all?([:scope_ref | @revisions], &positive?(payload[&1])) and
      case payload.target_type do
        "article" ->
          payload.resource_ref == payload.article_id and payload.phase in ["current", "closed"]

        "comment" ->
          payload.phase == "current" and comment?(payload.resource_ref)

        _ ->
          false
      end
  end

  @doc false
  def valid_page?(payload), do: uuid?(payload.source_event_id) and comment?(payload.after_ref)

  @doc false
  def valid_module?(payload) do
    payload.type in ["community", "module"] and payload.thread in @threads and
      positive?(payload.community_id) and
      uuid?(payload.operation_ref) and
      is_boolean(payload.enabled) and
      (payload.after_scope == "0" or comment?(payload.after_scope))
  end

  defp positive?(value), do: is_integer(value) and value in 1..9_223_372_036_854_775_807

  defp uuid?(value) do
    is_binary(value) and byte_size(value) == 36 and Ecto.UUID.cast(value) == {:ok, value}
  end

  defp comment?(value) when is_binary(value) and byte_size(value) in 1..19 do
    case Integer.parse(value) do
      {id, ""} -> positive?(id) and Integer.to_string(id) == value
      _ -> false
    end
  end

  defp comment?(_), do: false

  @impl true
  @doc false
  def handle(%{type: :artiment_search_module} = event, _) do
    CMS.SearchArtiments.ModuleScan.run(event)
  end

  def handle(event, _) do
    with {:ok, root, cursor} <- origin(event),
         {:ok, next} <- receive_source(root.payload, cursor),
         {:ok, _} <- continue(root, event, next) do
      {:ok, :completed}
    else
      {:error, :source_conflict} -> {:error, {:failed, :source_conflict}}
      {:error, _} -> {:error, {:retry, :search_source_unavailable}}
    end
  end

  defp origin(%{type: :artiment_search_source} = event), do: {:ok, event, nil}

  defp origin(%{type: :artiment_search_page, payload: page, meta: meta}) do
    with {:ok, root} <-
           EventHub.source_event(
             EventHub.registry!(),
             page.source_event_id,
             :artiment_search_source,
             1
           ),
         true <-
           root.payload.target_type == "article" and root.meta.operation_ref == meta.operation_ref,
         true <-
           root.meta.occurred_at == meta.occurred_at and meta.suboperation_ref == page.after_ref do
      {:ok, root,
       {:comment, String.to_existing_atom(root.payload.thread), page.after_ref,
        root.payload.scope_ref}}
    else
      false -> {:error, :source_conflict}
      error -> error
    end
  end

  defp receive_source(%{target_type: "article", phase: "closed"} = payload, cursor) do
    key =
      {:article, String.to_existing_atom(payload.thread), payload.article_id, payload.scope_ref}

    RevisionProjection.receive_closed_scope_in_transaction(
      key,
      Map.take(payload, @revisions),
      cursor
    )
  end

  defp receive_source(%{target_type: "article"} = payload, cursor) do
    key =
      {:article, String.to_existing_atom(payload.thread), payload.article_id, payload.scope_ref}

    RevisionProjection.receive_scope_in_transaction(key, Map.take(payload, @revisions), cursor)
  end

  defp receive_source(%{target_type: "comment"} = payload, nil) do
    key =
      {:comment, String.to_existing_atom(payload.thread), payload.resource_ref, payload.scope_ref}

    with {:ok, _} <-
           RevisionProjection.receive_in_transaction(key, :current, Map.take(payload, @revisions)) do
      {:ok, nil}
    end
  end

  defp continue(_, _, nil), do: {:ok, :done}

  defp continue(root, event, {:comment, _, id, _}) do
    meta = %EventHub.Meta{
      operation_ref: root.meta.operation_ref,
      occurred_at: root.meta.occurred_at,
      causation_id: event.id,
      suboperation_ref: id
    }

    EventHub.persist(
      EventHub.registry!(),
      :artiment_search_page,
      1,
      %{source_event_id: root.id, after_ref: id},
      meta
    )
  end
end
