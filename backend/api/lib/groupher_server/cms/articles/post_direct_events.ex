defmodule GroupherServer.CMS.Articles.PostDirectEvents do
  @moduledoc """
  受控装配的 Post 首发直接提及工作。原 P1、R 和收件人共同定位同一依据。
  发布与撤销各登记一个可重放工作，消费始终复查原事实与当前资格。

      Post 发布或撤销 -> 站内工作 -> 来源核验 -> Subs 站内归因
  """

  use GroupherServer.EventHub, key: :isolated_post_direct, isolated: true

  @identity [:instance_id, :scope_ref]
  @compare [:occurrence_ref, :recipient_id, :source_event_id]

  event(:post_direct_requested,
    required: @identity ++ @compare,
    identity: @identity,
    compare: @compare,
    validator: :valid?,
    require_suboperation: true
  )

  event(:post_direct_revoked,
    required: @identity ++ @compare,
    identity: @identity,
    compare: @compare,
    validator: :valid?,
    require_suboperation: true
  )

  event(:post_direct_scope_closed,
    required: @identity ++ @compare,
    identity: @identity,
    compare: @compare,
    validator: :valid?,
    require_suboperation: true
  )

  listen([:post_direct_requested, :post_direct_revoked, :post_direct_scope_closed])

  alias GroupherServer.{CMS, EventHub, Repo, Subs}
  alias CMS.Articles.PostPublicationJoint

  defp enabled? do
    Subs.publication_live?() or
      (Subs.publication_enabled?() and
         Application.get_env(:groupher_server, :direct_preferences, false))
  end

  import Ecto.Query
  alias CMS.Model.Mentions.Receipt
  alias EventHub.Meta

  @doc "在 P1 原事务内按冻结凭据逐个登记，缺少直接提及时无需工作。"
  def register(root, receipts) do
    if enabled?() do
      register_all(receipts, fn receipt ->
        meta = %Meta{
          operation_ref: root.meta.operation_ref,
          suboperation_ref: receipt.instance_id,
          causation_id: root.id,
          occurred_at: receipt.occurred_at
        }

        payload = Map.put(Map.take(receipt, @identity ++ @compare), :source_event_id, root.id)

        EventHub.persist(
          PostPublicationJoint.registry!(),
          :post_direct_requested,
          1,
          payload,
          meta
        )
      end)
    else
      {:ok, :disabled}
    end
  end

  @doc "正文撤销在原编辑事务中按原 R 关联已登记的发布工作。"
  def revoked(%{selection_key: {:post, article, _, _}, operation_ref: operation}, ids)
      when ids != [] do
    if enabled?() do
      rows =
        Repo.all(
          from(r in Receipt,
            where:
              r.instance_id in ^ids and r.source_type == :post and r.source_ref == ^article and
                r.occurrence_type == :publication and not is_nil(r.revoked_at),
            order_by: [r.instance_id, r.scope_ref]
          )
        )

      register_all(rows, &register_change(&1, :post_direct_revoked, operation, &1.revoked_at))
    else
      {:ok, :disabled}
    end
  end

  def revoked(_, _), do: {:ok, :unchanged}

  @doc "在原逻辑绑定关闭事务中定位原 P1，独立终止该范围的站内事实。"
  def closed(instances, operation) do
    if enabled?() do
      scopes = Map.new(instances, &{&1.id, &1.closed_at})

      rows =
        Repo.all(
          from(r in Receipt,
            where:
              r.scope_ref in ^Map.keys(scopes) and r.scope_type == :binding and
                r.source_type == :post and r.occurrence_type == :publication,
            order_by: [r.scope_ref, r.instance_id]
          )
        )

      register_all(
        rows,
        &register_change(&1, :post_direct_scope_closed, operation, scopes[&1.scope_ref])
      )
    else
      {:ok, :disabled}
    end
  end

  defp register_all(rows, register) do
    Enum.reduce_while(rows, {:ok, :registered}, fn row, result ->
      case register.(row) do
        {:ok, _} -> {:cont, result}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp register_change(receipt, type, operation, time) do
    key = Jason.encode!([receipt.instance_id, receipt.scope_ref])
    registry = PostPublicationJoint.registry!()

    with %EventHub.Model.Event{id: id} <-
           Repo.get_by(EventHub.Model.Event, type: "post_direct_requested", business_key: key),
         {:ok, original} <- EventHub.source_event(registry, id, :post_direct_requested, 1),
         true <-
           Map.take(original.payload, @identity ++ [:recipient_id, :occurrence_ref]) ==
             Map.take(receipt, @identity ++ [:recipient_id, :occurrence_ref]) do
      meta = %Meta{
        operation_ref: operation,
        suboperation_ref: receipt.instance_id,
        causation_id: id,
        occurred_at: time
      }

      EventHub.persist(registry, type, 1, original.payload, meta)
    else
      nil -> default_owned?(receipt.occurrence_ref)
      _ -> {:error, :direct_source_unavailable}
    end
  end

  defp default_owned?(occurrence_ref) do
    with %EventHub.Model.Event{} = origin <-
           Repo.get_by(EventHub.Model.Event,
             type: "post_first_visible",
             business_key: Jason.encode!([occurrence_ref])
           ),
         {:ok, %{payload: %{occurrence_ref: ^occurrence_ref}}} <-
           EventHub.verify_source(EventHub.comment_outbox!(), origin) do
      {:ok, :default_transport}
    else
      _ -> {:error, :direct_source_unavailable}
    end
  end

  @doc false
  def valid?(payload) do
    Enum.all?([payload.instance_id, payload.occurrence_ref, payload.source_event_id], fn id ->
      is_binary(id) and Ecto.UUID.cast(id) == {:ok, id}
    end) and
      Enum.all?([payload.scope_ref, payload.recipient_id], &(is_integer(&1) and &1 > 0))
  end

  @impl true
  def handle(event, meta) do
    with true <- enabled?() and Repo.in_transaction?(),
         true <-
           meta.item_key == "main" and event.meta.suboperation_ref == event.payload.instance_id,
         {:ok, root} <- original(event),
         {:ok, _} <-
           Subs.project_isolated_post_direct_in_transaction(root, event.payload, event.type) do
      {:ok, :completed}
    else
      false -> {:error, {:failed, :direct_source_conflict}}
      {:error, :direct_source_conflict} -> {:error, {:failed, :direct_source_conflict}}
      {:error, :direct_evidence_pending} -> {:error, {:retry, :direct_evidence_pending}}
      {:error, _} -> {:error, {:retry, :direct_source_unavailable}}
    end
  end

  defp original(%{type: :post_direct_requested, payload: payload, meta: meta}) do
    with true <- meta.causation_id == payload.source_event_id,
         {:ok, root} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             payload.source_event_id,
             :post_first_visible,
             1
           ),
         true <-
           root.meta.operation_ref == meta.operation_ref and
             root.meta.occurred_at == meta.occurred_at do
      {:ok, root}
    else
      false -> {:error, :direct_source_conflict}
      {:error, _} = error -> error
    end
  end

  defp original(%{type: type, payload: payload, meta: meta})
       when type in [:post_direct_revoked, :post_direct_scope_closed] do
    with {:ok, event} <-
           EventHub.source_event(
             PostPublicationJoint.registry!(),
             meta.causation_id,
             :post_direct_requested,
             1
           ),
         true <- event.payload == payload do
      original(event)
    else
      false -> {:error, :direct_source_conflict}
      {:error, _} = error -> error
    end
  end
end
