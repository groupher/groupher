defmodule GroupherServer.Messaging.ViewerInbox do
  @moduledoc """
  收件人端读取入口。授权修订只取服务端持久值，列表使用有界扫描及不透明阅读引用。

      本人 -> 当前授权 -> 可见展示 -> 原阅读界与未读摘要
  """

  alias GroupherServer.Messaging
  alias Messaging.{ErrorCat, NotificationAccess, NotificationRead, NotificationScan}

  @limit 500
  @streams [:notification, :mention]

  @doc "按当前授权和固定成员水位读取本人分类。未完成时只返回继续位置。"
  def page(recipient, stream, first, cursor) when stream in @streams do
    authorize = NotificationAccess.scoped_authorizer(recipient)

    with {:ok, revision, _} <- NotificationAccess.authorize(recipient, []),
         {:ok, result} <-
           NotificationScan.page(
             recipient,
             to_string(stream),
             revision,
             first,
             @limit,
             cursor,
             authorize
           ) do
      {:ok, result}
    else
      _ -> {:error, ErrorCat.inbox_unavailable()}
    end
  end

  def page(_, _, _, _), do: {:error, ErrorCat.inbox_unavailable()}

  @doc "每次重新核对授权，直接读取 Messaging 的分类摘要。"
  def summary(recipient) do
    authorize = NotificationAccess.scoped_authorizer(recipient)

    with {:ok, counts} <- NotificationRead.checked_summary(recipient, @limit, authorize) do
      total = counts.mention + counts.notification

      {:ok,
       %{
         is_empty: total == 0,
         unread_total_count: total,
         unread_mentions_count: counts.mention,
         unread_notifications_count: counts.notification
       }}
    else
      _ -> {:error, ErrorCat.inbox_unavailable()}
    end
  end

  @doc "只确认签发给本人且仍具备权限的原始引用。"
  def confirm(recipient, reference) do
    NotificationRead.confirm(
      recipient,
      reference,
      NotificationAccess.scoped_authorizer(recipient)
    )
    |> confirm_result()
  end

  @doc "以操作编号续读同一个分类，保留首次上界。"
  def all(recipient, stream, operation) when stream in @streams do
    NotificationRead.all(
      recipient,
      to_string(stream),
      operation,
      NotificationAccess.scoped_authorizer(recipient)
    )
    |> confirm_result()
  end

  def all(_, _, _), do: {:error, ErrorCat.inbox_unavailable()}

  defp confirm_result({:ok, count}) when is_integer(count) do
    {:ok, %{state: :complete, affected_count: count}}
  end

  defp confirm_result({:ok, %{state: state, affected_count: _}} = result)
       when state in [:pending, :partial] do
    result
  end

  defp confirm_result({:error, _}), do: {:error, ErrorCat.inbox_unavailable()}
end
