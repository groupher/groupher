defmodule GroupherServer.CMS.Outbox.Workflow.MentionNotification do
  @moduledoc """
  隔离没有原发生和冻结渠道的旧提及载荷，与现行站内事实分开对账。

      旧 Oban 唤醒 -> 取消工作 -> 保留原 Outbox 行
  """

  alias GroupherServer.CMS
  alias CMS.Comments.NoticeOutbox

  @doc "取消旧通知工作，保留载荷和原状态供停写核对。"
  @spec perform(Oban.Job.t()) :: Oban.Worker.result()
  def perform(%Oban.Job{args: %{"event_id" => event_id}}) when is_binary(event_id) do
    case GroupherServer.Repo.get(CMS.Outbox.Event, event_id) do
      %{event: "comment.inbox_delivery", resource_type: "comment_notice"} ->
        execute(event_id, &NoticeOutbox.deliver/1)

      %{event: "article.inbox_delivery", resource_type: "article_notice"} ->
        execute(event_id, &CMS.Articles.MentionOutbox.deliver/1)

      _ ->
        {:cancel, :mention_origin_unverified}
    end
  end

  def perform(_job), do: {:error, CMS.ErrorCat.invalid_mention_notification_event()}

  defp execute(id, consumer) do
    case CMS.Outbox.execute(id, consumer, on_error: :retry) do
      {:ok, _} -> {:ok, :pass}
      {:busy, seconds} -> {:snooze, seconds}
      {:snooze, seconds} -> {:snooze, seconds}
      {:error, reason} -> {:error, reason}
    end
  end
end
