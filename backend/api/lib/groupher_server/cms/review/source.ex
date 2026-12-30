defmodule GroupherServer.CMS.Review.Source do
  @moduledoc """
  在 Post 审核原请求事务保存最小发生。定向交接只在可信工作领取后执行，
  交接完成后由原 Outbox 和 Jobs 负责供应商结果及恢复。

      ArtimentReview -> EventHub -> 定向意图及原任务
  """

  use GroupherServer.EventHub, key: :review_handoff
  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Model.{Article, ArtimentReview}
  alias CMS.Review.Effects
  alias EventHub.{Event, Meta}

  @identity [:request_id]
  @proof [:operation_ref, :article_id, :scope_ref]

  event(:artiment_review_registered,
    required: @identity ++ @proof,
    identity: @identity,
    compare: @proof,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  listen([:artiment_review_registered])

  @doc "只接受真实请求、原操作、文章标识及平台或社区范围。"
  def valid?(data) do
    Enum.all?(
      [data.request_id, data.operation_ref, data.article_id],
      &(Ecto.UUID.cast(&1) == {:ok, &1})
    ) and
      is_integer(data.scope_ref) and data.scope_ref in 0..9_223_372_036_854_775_807
  end

  @doc "只在 Post 逐作用域审核路径内选择唯一登记方式。"
  def register(%ArtimentReview{target_type: :article} = request, false) do
    case EventHub.live_registry(:review) do
      {:ok, registry} ->
        if Repo.exists?(
             from(a in Article, where: a.id == ^request.article_id and a.thread == :post)
           ) do
          meta = %Meta{
            operation_ref: request.operation_ref,
            suboperation_ref: request.id,
            occurred_at: request.inserted_at
          }

          EventHub.persist(registry, :artiment_review_registered, 1, fields(request), meta)
        else
          Effects.enqueue_artiment_review(request, false)
        end

      {:error, :event_hub_disabled} ->
        Effects.enqueue_artiment_review(request, false)

      {:error, _} = error ->
        error
    end
  end

  def register(request, deferred), do: Effects.enqueue_artiment_review(request, deferred)

  @doc "Docs 使用原审核 Outbox，保留注册表故障的拒绝语义。"
  def register_docs_batch(requests) do
    case EventHub.live_registry(:review) do
      {:ok, _} -> Effects.enqueue_doc_reviews_batch(requests)
      {:error, :event_hub_disabled} -> Effects.enqueue_doc_reviews_batch(requests)
      {:error, _} = error -> error
    end
  end

  defp fields(request) do
    %{
      request_id: request.id,
      operation_ref: request.operation_ref,
      article_id: request.article_id,
      scope_ref: request.community_id || 0
    }
  end

  @doc "原请求未被取代、未过期且目标有效时登记原领域工作。"
  @impl true
  def handle(%Event{} = event, %Meta{} = meta) do
    with {:ok, request} <- original(event, meta),
         {:ok, _work} <- Effects.handoff(request) do
      {:ok, :completed}
    else
      {:error, :review_source_invalid} ->
        {:error, {:failed, :review_source_invalid}}

      {:error, :review_request_not_recoverable} ->
        {:error, {:failed, :review_request_not_recoverable}}

      {:error, _} ->
        {:error, {:retry, :review_handoff_unverified}}
    end
  end

  @doc "Runner 在确认前再次核验与原请求一致的定向意图和有效任务。"
  @impl true
  def verify_handoff(event, meta) do
    with {:ok, request} <- original(event, meta) do
      Effects.verify_handoff(request)
    end
  end

  defp original(%Event{type: :artiment_review_registered, version: 1} = event, meta) do
    with true <- Repo.in_transaction?() and meta.event_id == event.id,
         %EventHub.Model.Event{} = stored <- Repo.get(EventHub.Model.Event, event.id),
         {:ok, ^event} <- EventHub.verify_source(stored),
         %ArtimentReview{target_type: :article} = request <-
           Repo.one(
             from(r in ArtimentReview,
               where: r.id == ^event.payload.request_id,
               lock: "FOR UPDATE"
             )
           ),
         true <- fields(request) == event.payload,
         true <-
           request.operation_ref == event.meta.operation_ref and
             request.id == event.meta.suboperation_ref and
             request.inserted_at == event.meta.occurred_at,
         {:ok, :pass} <- eligible(request) do
      {:ok, request}
    else
      {:error, _} = error -> error
      _ -> {:error, :review_source_invalid}
    end
  end

  defp eligible(request) do
    if request.state == :queued and is_nil(request.replaced_at) and is_nil(request.outdated_at) and
         DateTime.compare(request.payload_expires_at, DateTime.utc_now(:second)) == :gt and
         CMS.Review.Results.validate_current_target(request) == {:ok, :pass} do
      {:ok, :pass}
    else
      {:error, :review_request_not_recoverable}
    end
  end
end
