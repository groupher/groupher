defmodule GroupherServer.CMS.Comments.NoticeOutbox do
  @moduledoc """
  关闭新传输时，原评论事实经既有 Outbox 领取及复核。

      NoticeFact -> Outbox -> 原事实身份与渠道 -> 统一站内事实
  """
  alias GroupherServer.{CMS, EventHub, Repo}
  alias CMS.Comments.{NoticeDelivery, NoticeReview}
  alias CMS.Outbox.Event
  alias EventHub.Model

  @route "原事务已登记评论 Outbox"
  @types ~w(post_comment_noticed post_comment_notice_rechecked post_comment_review_page)a

  @doc "只有旧传输拥有的原事实需要额外唤醒。"
  def handoff(event) do
    case Repo.get(Model.Event, event.id) do
      %{expected_routes: %{"unused_reason" => @route}} ->
        with {:ok, _} <- CMS.Comments.Effects.enqueue_notice_delivery(event),
             {:ok, _} <- EventHub.settle_source_only(EventHub.comment_outbox!(), event.id) do
          {:ok, :recorded}
        end

      %{expected_routes: %{"listeners" => listeners}}
      when is_map_key(listeners, "post_comment_notice") or
             is_map_key(listeners, "post_comment_review") ->
        {:ok, :pass}

      _ ->
        {:error, :invalid_comment_notice_route}
    end
  end

  @doc "在同一事务收束无监听的原范围锚点。"
  def handoff_marker(registry, event) do
    if registry == EventHub.comment_outbox!() do
      EventHub.settle_source_only(registry, event.id)
    else
      {:ok, :marked}
    end
  end

  @doc "校验不可变来源引用，拒绝无法辨认的旧载荷。"
  def payload_projection(%{"origin_ref" => id} = data) when is_binary(id) do
    if Ecto.UUID.cast(id) == {:ok, id} do
      Event.project_fields(data, ["origin_ref"])
    else
      {:error, :invalid_comment_notice_route}
    end
  end

  def payload_projection(_), do: {:error, :invalid_comment_notice_route}

  @doc "核验由原事务登记的事件及传输归属。"
  def deliver(%Event{resource_id: id, operation_ref: operation, data: %{"origin_ref" => id}}) do
    Repo.transact_result(fn ->
      with {:error, :event_hub_disabled} <- EventHub.live_registry(:direct_mentions),
           %Model.Event{operation_ref: ^operation, expected_routes: %{"unused_reason" => @route}} =
             row <-
             Repo.get(Model.Event, id),
           type when not is_nil(type) <- Enum.find(@types, &(to_string(&1) == row.type)),
           {:ok, origin} <- EventHub.source_event(EventHub.comment_outbox!(), id, type, 1) do
        consume(origin)
      else
        _ -> {:error, :invalid_comment_notice_route}
      end
    end)
    |> case do
      {:error, {:retry, :temporarily_hidden}} -> {:defer, 3600}
      {:ok, :doc_mention_waiting} -> {:defer, 3600}
      result -> result
    end
  end

  def deliver(_), do: {:error, :invalid_comment_notice_route}

  defp consume(%{type: :post_comment_review_page} = event) do
    NoticeReview.handle(event, %{item_key: "main"})
  end

  defp consume(%{payload: %{recipient_id: id}} = event) do
    NoticeDelivery.handle(event, %{item_key: Jason.encode!([:target, :user, [id]])})
  end
end
