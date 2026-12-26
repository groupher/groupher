defmodule GroupherServer.Test.CMS.Articles.CoAuthors.EffectsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, Jobs, Messaging}
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Model.Article
  alias CMS.Outbox.Event
  alias Jobs.CMSOutboxArticleCoAuthor
  alias Messaging.{NotificationRequest, NotificationStore}

  test "request notice reaches the subject through the durable Outbox path" do
    {_, post, _, actor} = mock_article(:post)
    {:ok, recipient} = db_insert(:user)
    article = Repo.get!(Article, post.id)

    operation = Ecto.UUID.generate()

    assert {:ok, request} =
             CreateRequest.execute(
               article,
               recipient,
               :invite,
               %{"article.read_draft" => true},
               actor,
               operation
             )

    event = Repo.one!(from(event in Event, where: event.resource_id == ^request.id))
    assert event.event == "article.co_author_request"
    assert event.resource_type == "article_co_author_request"
    assert event.data["request_id"] == request.id
    assert event.data["recipient_id"] == recipient.id
    assert event.data["request_type"] == "article_co_author"

    assert {:ok, :pass} =
             CMSOutboxArticleCoAuthor.perform(%Oban.Job{args: %{"event_id" => event.id}})

    assert Repo.get!(Event, event.id).status == :done

    assert {:ok, [%{id: notice}]} = NotificationStore.page(recipient.id, 10)

    assert {:ok, %{id: id, type: :invite, status: :pending}} =
             NotificationRequest.detail(recipient.id, notice)

    assert id == request.id
    assert event.data["event_type"] == "created"

    assert {:ok, :pass} =
             CMSOutboxArticleCoAuthor.perform(%Oban.Job{args: %{"event_id" => event.id}})

    assert {:ok, [%{id: ^notice}]} = NotificationStore.page(recipient.id, 10)
  end

  test "the recovery worker factory accepts co-author Outbox workers" do
    event_id = Ecto.UUID.generate()

    assert {:ok, changeset} = Jobs.outbox_new(CMSOutboxArticleCoAuthor, %{event_id: event_id})
    assert changeset.changes.args == %{event_id: event_id}
  end
end
