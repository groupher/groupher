defmodule GroupherServer.CMS.Tickets.Effects.Notifications do
  @moduledoc """
  从 Ticket 命令事务捕获当前公开发生和原收件人依据。
  历史 Outbox 意图没有原名单，保留为需要人工对账的失败。

      Ticket 命令 -> 原发生与收件人依据 -> 统一收件箱
  """

  alias GroupherServer.{Activity, CMS, EventHub, Jobs, Repo}
  alias Activity.Model.TicketLog
  alias CMS.Model.TicketUpdate
  alias CMS.Tickets.{NoticeDelivery, NoticeFact}

  @doc "捕获公开发布和状态变更。"
  def enqueue_activity(
        community,
        %{type: :user} = state,
        %TicketLog{action: action} = activity,
        actor,
        operation
      )
      when action in [:work_status_changed, :published] do
    capture(community, state, activity, actor, operation)
  end

  def enqueue_activity(_, _, _, _, _), do: {:ok, :pass}

  @doc "捕获公开更新发生。"
  def enqueue_update(
        community,
        %{type: :user} = state,
        %TicketUpdate{visibility: :public} = update,
        actor,
        operation
      ) do
    capture(community, state, update, actor, operation)
  end

  def enqueue_update(_, _, _, _, _), do: {:ok, :pass}

  defp capture(community, state, source, actor, operation) do
    NoticeFact.capture(community, state, source, actor, operation)
  end

  @doc "按 Outbox 冻结的引用交付，历史缺证返回终止错误。"
  def deliver(%{
        event: "ticket.inbox_delivery",
        resource_id: ticket,
        operation_ref: operation,
        data: data
      }) do
    Repo.transact_result(fn ->
      with {:error, :event_hub_disabled} <- EventHub.live_registry(:ticket_notice),
           %{"origin_ref" => raw_id, "origin_type" => kind} <- data,
           {:ok, id} <- Ecto.UUID.cast(raw_id),
           type when not is_nil(type) <- source_type(kind),
           %EventHub.Model.Event{expected_routes: routes} <- Repo.get(EventHub.Model.Event, id),
           true <- NoticeFact.outbox_routes?(routes),
           {:ok, event} <- EventHub.source_event(NoticeFact.registry!(), id, type, 1),
           true <- event.meta.operation_ref == operation,
           {:ok, original} <- original(event),
           true <- original.payload.ticket_ref == ticket do
        key = Jason.encode!([:target, :user, [event.payload.recipient_id]])

        case NoticeDelivery.handle(event, %{item_key: key}) do
          {:error, {:failed, _}} ->
            {:error, CMS.Tickets.ErrorCat.ticket_notice_original_audience_missing()}

          {:error, {:retry, reason}} ->
            {:error, reason}

          {:ok, _} = result ->
            result
        end
      else
        _ -> {:error, CMS.Tickets.ErrorCat.ticket_notice_original_audience_missing()}
      end
    end)
  end

  def deliver(%{event: "ticket.notification"}) do
    {:error, CMS.Tickets.ErrorCat.ticket_notice_original_audience_missing()}
  end

  def deliver(_), do: {:error, CMS.Tickets.ErrorCat.invalid_ticket_content()}

  defp source_type("ticket_noticed"), do: :ticket_noticed
  defp source_type("ticket_notice_rechecked"), do: :ticket_notice_rechecked
  defp source_type(_), do: nil

  defp original(%EventHub.Event{type: :ticket_noticed} = event), do: {:ok, event}

  defp original(%EventHub.Event{type: :ticket_notice_rechecked, payload: payload}) do
    EventHub.source_event(NoticeFact.registry!(), payload.origin_ref, :ticket_noticed, 1)
  end

  @doc "保留新旧在途记录的不可变字段投影。"
  def payload_projection("ticket.inbox_delivery", data) do
    CMS.Outbox.Event.project_fields(data, ["origin_ref", "origin_type"])
  end

  def payload_projection("ticket.notification", data) do
    CMS.Outbox.Event.project_fields(data, ["source_type", "source_id"])
  end

  def payload_projection(event, _), do: {:error, {:outbox_event_owner_missing, event}}

  @doc "在原 Ticket 事实事务中登记通知领取。"
  def enqueue_notice_delivery(event, ticket_ref) do
    CMS.Outbox.send(%{
      event: "ticket.inbox_delivery",
      worker: Jobs.CMSOutboxTicket,
      resource_type: "ticket",
      resource_id: ticket_ref,
      operation_ref: event.meta.operation_ref,
      dedupe_key: CMS.Outbox.DedupeKey.encode([event.id]),
      data: %{
        "origin_ref" => event.id,
        "origin_type" => Atom.to_string(event.type)
      }
    })
  end
end
