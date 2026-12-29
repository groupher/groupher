defmodule GroupherServer.Test.CMS.Articles.CoAuthors.OutboxAckReplayTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Jobs, Messaging}
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Model.Article
  alias CMS.Outbox
  alias CMS.Outbox.Event
  alias Jobs.CMSOutboxArticleCoAuthor
  alias Messaging.{NotificationRead, NotificationStore}

  test "直接消费已写入成员时原待处理 Outbox 补确认" do
    {event, recipient} = original_request()
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert %Event{status: :waiting, attempts: 0} = Repo.get!(Event, event.id)
    assert_replay(event, recipient, 1)
  end

  test "消费提交后确认前中断，租约过期后重领并保留原成员" do
    {event, recipient} = original_request()

    assert catch_throw(
             Outbox.execute(event.id, fn claimed ->
               assert {:ok, :created} = Messaging.notify(:article_co_author_request, claimed)
               throw(:before_outbox_ack)
             end)
           ) == :before_outbox_ack

    assert %Event{status: :running, attempts: 1} = claimed = Repo.get!(Event, event.id)
    job = %Oban.Job{args: %{"event_id" => event.id}, attempt: 2, max_attempts: 3}
    assert {:snooze, seconds} = CMSOutboxArticleCoAuthor.perform(job)
    assert seconds > 0

    claimed
    |> Ecto.Changeset.change(locked_at: DateTime.add(DateTime.utc_now(:second), -300, :second))
    |> Repo.update!()

    assert_replay(event, recipient, 2)
  end

  defp original_request do
    {_, post, _, actor} = mock_article(:post)
    {:ok, recipient} = db_insert(:user)
    article = Repo.get!(Article, post.id)

    assert {:ok, request} =
             CreateRequest.execute(
               article,
               recipient,
               :invite,
               %{"article.read_draft" => true},
               actor,
               Ecto.UUID.generate()
             )

    assert %Event{status: :waiting, attempts: 0} =
             event =
             Repo.get_by!(Event, event: "article.co_author_request", resource_id: request.id)

    {event, recipient}
  end

  defp assert_replay(event, recipient, claim_count) do
    assert {:ok, [%{id: message, notice_id: notice}]} = NotificationStore.page(recipient.id, 10)
    job = %Oban.Job{args: %{"event_id" => event.id}, attempt: claim_count, max_attempts: 3}
    assert {:ok, :pass} = CMSOutboxArticleCoAuthor.perform(job)
    assert %Event{status: :done, attempts: ^claim_count} = Repo.get!(Event, event.id)
    assert {:ok, :pass} = CMSOutboxArticleCoAuthor.perform(job)
    assert %Event{status: :done, attempts: ^claim_count} = Repo.get!(Event, event.id)
    assert {:ok, [%{id: ^message, notice_id: ^notice}]} = NotificationStore.page(recipient.id, 10)
    assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient.id)
  end
end
