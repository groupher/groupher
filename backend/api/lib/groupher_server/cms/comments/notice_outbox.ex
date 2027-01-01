defmodule GroupherServer.CMS.Comments.NoticeOutbox do
  @moduledoc """
  关闭新传输时，原评论事实经既有 Outbox 领取及复核。

      NoticeFact -> Outbox -> 原事实身份与渠道 -> 统一站内事实
  """
  import Ecto.Query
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

  @doc "按持久化路由区分监听器和原 Outbox，逐条保留来源及去重身份。"
  def handoff_batch([]), do: {:ok, :pass}

  def handoff_batch(events) do
    ids = Enum.map(events, & &1.id)

    routes =
      Repo.all(from(e in Model.Event, where: e.id in ^ids, select: {e.id, e.expected_routes}))
      |> Map.new()

    with {:ok, legacy} <- legacy_events(events, routes),
         {:ok, _} <- enqueue_batch(legacy),
         {:ok, _} <-
           EventHub.batch_settle_source_only(
             EventHub.comment_outbox!(),
             Enum.map(legacy, & &1.id)
           ) do
      {:ok, :pass}
    end
  end

  defp legacy_events(events, routes) do
    Enum.reduce_while(events, {:ok, []}, fn event, {:ok, acc} ->
      case routes[event.id] do
        %{"unused_reason" => @route} ->
          {:cont, {:ok, [event | acc]}}

        %{"listeners" => listeners}
        when is_map_key(listeners, "post_comment_notice") or
               is_map_key(listeners, "post_comment_review") ->
          {:cont, {:ok, acc}}

        _ ->
          {:halt, {:error, :invalid_comment_notice_route}}
      end
    end)
  end

  defp enqueue_batch([]), do: {:ok, :pass}

  defp enqueue_batch(events) do
    attrs =
      for event <- Enum.reverse(events) do
        %{
          event: "comment.inbox_delivery",
          worker: GroupherServer.Jobs.CMSMentionNotifier,
          resource_type: "comment_notice",
          resource_id: event.id,
          operation_ref: event.meta.operation_ref,
          dedupe_key: CMS.Outbox.DedupeKey.encode([event.id]),
          data: %{"origin_ref" => event.id}
        }
      end

    CMS.Outbox.send_batch(attrs)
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
