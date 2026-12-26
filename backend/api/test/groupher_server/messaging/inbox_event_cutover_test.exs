defmodule GroupherServer.Test.Messaging.InboxEventCutoverTest do
  @moduledoc "真实 CMS 命令的首次发布和请求交接，核对唯一事实和重放。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging}
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Model.{Article, ArticlePublic, ArticleSnapshot, CommunityAdmin}
  alias CMS.Outbox.Event
  alias Messaging.{NotificationRead, NotificationRequest, NotificationSnapshot, NotificationStore}

  test "首发事务冻结独立发生与业务时间，重放只保留原名单" do
    {community, article, _, recipient} = mock_article(:post)

    event =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    public = Repo.get!(ArticlePublic, article.id)
    assert {:ok, _, 0} = DateTime.from_iso8601(event.data["occurred_at"])
    assert event.data["occurred_at"] == DateTime.to_iso8601(public.published_at)
    assert {:ok, _} = Ecto.UUID.cast(event.data["occurrence_ref"])
    refute event.data["occurrence_ref"] == event.id
    article = Repo.get!(Article, article.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id)
    {:ok, other} = db_insert(:user)
    Repo.insert!(%CommunityAdmin{community_id: community.id, user_id: other.id})

    repeat = fn time, operation ->
      CMS.Articles.Effects.enqueue_first_publish_notification(
        article,
        community,
        snapshot,
        public.published_by_id,
        time,
        operation
      )
    end

    assert {:ok, {:ok, original}} =
             Repo.transaction(fn -> repeat.(public.published_at, event.operation_ref) end)

    assert original.id == event.id
    assert original.data == event.data
    refute other.id in original.data["notify_user_ids"]

    assert {:ok, {:error, :first_publication_identity_conflict}} =
             Repo.transaction(fn ->
               repeat.(DateTime.add(public.published_at, 1), event.operation_ref)
             end)

    assert {:ok, {:error, :first_publication_identity_conflict}} =
             Repo.transaction(fn -> repeat.(public.published_at, Ecto.UUID.generate()) end)

    assert {:error, :invalid_first_publication_notice} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | data: Map.delete(event.data, "occurred_at")
             })

    assert {:ok, :captured} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(event)

    assert {:ok, :replayed} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(event)

    assert {:ok, :replayed} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | id: Ecto.UUID.generate()
             })

    assert {:error, :snapshot_conflict} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | data: Map.put(event.data, "occurrence_ref", Ecto.UUID.generate())
             })

    assert {:error, :snapshot_conflict} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | data: Map.put(event.data, "notify_user_ids", [other.id])
             })

    assert {:ok, []} = NotificationStore.page(other.id, 10)
    assert {:ok, [%{activity_at: time}]} = NotificationStore.page(recipient.id, 10)
    assert DateTime.compare(time, public.published_at) == :eq
    assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient.id)
    assert {:ok, %{"author" => author}} = NotificationSnapshot.publication(recipient.id, event.id)
    assert author["id"] == event.data["author"]["id"]
    assert :error == Map.fetch(event.data, "recipient_ids")
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.Inbox.summary(recipient)

    assert {:error, %{reason: :inbox_unavailable}} =
             Accounts.Inbox.page(recipient, :notification, %GroupherServer.Pagi.Params.Cursor{
               first: 10
             })
  end

  test "共同作者请求按原始事件认领，重复交接不会再增加未读" do
    {_, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)

    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, :replayed} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, [%{id: message}]} = NotificationStore.page(subject.id, 10)
    assert {:ok, %{id: id}} = NotificationRequest.detail(subject.id, message)
    assert id == request.id
    assert {:ok, %{notification: 1}} = NotificationRead.summary(subject.id)

    assert 1 ==
             Repo.aggregate(
               from(n in "notice_facts",
                 where: n.recipient_id == ^subject.id and n.occurrence_type == "request"
               ),
               :count,
               prefix: "messaging"
             )
  end
end
