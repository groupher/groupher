defmodule GroupherServer.Test.Messaging.FirstPublicationTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Messaging}
  alias Accounts.Model.User
  alias CMS.Model.{CommunityAdmin, Embeds}
  alias CMS.Outbox.Event
  alias Messaging.Model.Notice
  alias Messaging.Notices.Dedup
  alias Messaging.{NotificationRead, NotificationSnapshot, NotificationStore}

  setup do
    {community, article, _, author} = mock_article(:post)
    author = Repo.update!(Ecto.Changeset.change(author, nickname: "Frozen author"))
    {:ok, recipient} = db_insert(:user)
    Repo.insert!(%CommunityAdmin{community_id: community.id, user_id: recipient.id})
    event = event(author, [author.id, recipient.id], article.id, community.id)
    %{author: author, recipient: recipient, event: event}
  end

  test "captured recipients including the author receive the frozen content and author", f do
    Repo.update!(Ecto.Changeset.change(f.author, nickname: "Current author"))

    assert {:ok, :captured} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(f.event)

    for user <- [f.author, f.recipient] do
      assert {:ok, [%{shape: "single"}]} = NotificationStore.page(user.id, 10)
      assert {:ok, %{notification: 1}} = NotificationRead.summary(user.id)

      assert {:ok,
              %{"article_id" => article, "title" => "Frozen public title", "author" => author}} =
               NotificationSnapshot.publication(user.id, f.event.id)

      assert article == f.event.resource_id
      assert author["id"] == f.author.id
      assert author["nickname"] == "Frozen author"
    end

    assert Repo.aggregate(notices(f), :count) == 0
    assert Repo.aggregate(deliveries(f.event), :count) == 0
  end

  test "replaying the original occurrence preserves the recipient's read state", f do
    assert {:ok, :captured} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(f.event)

    assert {:ok, [%{id: id}]} = NotificationStore.page(f.recipient.id, 10)

    authorize = fn ids ->
      with {:ok, visible} <- NotificationSnapshot.authorized(f.recipient.id, ids) do
        {:ok, 1, visible}
      end
    end

    assert {:ok, ref} = NotificationRead.reference(f.recipient.id, id, authorize)
    assert {:ok, 1} = NotificationRead.confirm(f.recipient.id, ref, authorize)

    assert {:ok, :replayed} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(f.event)

    assert {:ok, [%{id: ^id, unread: false}]} = NotificationStore.page(f.recipient.id, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(f.recipient.id)
  end

  test "a different occurrence cannot replace the first publication for the same article and community",
       f do
    assert {:ok, _} = CMS.Articles.Effects.Publish.deliver_first_publish_notification(f.event)

    next = %{
      f.event
      | id: Ecto.UUID.generate(),
        operation_ref: Ecto.UUID.generate(),
        data: Map.put(f.event.data, "occurrence_ref", Ecto.UUID.generate())
    }

    assert {:error, :snapshot_conflict} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(next)

    for user <- [f.author, f.recipient] do
      assert {:ok, [%{shape: "single"}]} = NotificationStore.page(user.id, 10)
      assert {:ok, %{notification: 1}} = NotificationRead.summary(user.id)
    end
  end

  test "a missing later recipient rolls earlier claims, notices and mailbox work back", f do
    missing_id = Repo.aggregate(User, :max, :id) + 100_000

    broken = %{
      f.event
      | data: Map.put(f.event.data, "notify_user_ids", [f.author.id, missing_id])
    }

    before = facts(f)

    assert {:error, :missing_recipient} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(broken)

    assert facts(f) == before
    assert {:ok, []} = NotificationStore.page(f.author.id, 10)
    assert {:ok, %{notification: 0}} = NotificationRead.summary(f.author.id)
    assert {:error, :unavailable} = NotificationSnapshot.publication(f.author.id, f.event.id)
  end

  test "malformed or unsupported source events fail without claiming a recipient", f do
    variants = [
      %{f.event | contract_version: 99},
      %{f.event | operation_ref: nil},
      %{f.event | data: Map.delete(f.event.data, "binding_instance_id")},
      %{f.event | data: Map.put(f.event.data, "binding_instance_id", 0)},
      %{f.event | data: Map.delete(f.event.data, "occurred_at")},
      %{f.event | data: Map.delete(f.event.data, "occurrence_ref")},
      %{f.event | resource_id: Ecto.UUID.generate()},
      %{f.event | data: Map.delete(f.event.data, "author")},
      %{f.event | data: Map.put(f.event.data, "thread", "unknown")},
      %{f.event | data: Map.put(f.event.data, "thread", "account")},
      %{f.event | data: Map.put(f.event.data, "notify_user_ids", ["1"])},
      %{f.event | data: put_in(f.event.data, ["author", "user_id"], f.author.id + 1)},
      f.event.data
    ]

    before = facts(f)

    for invalid <- variants do
      assert {:error, :invalid_first_publication_notice} =
               CMS.Articles.Effects.Publish.deliver_first_publish_notification(invalid)
    end

    assert facts(f) == before
  end

  test "an intentionally empty captured recipient set succeeds without adding rows", f do
    empty = %{f.event | data: Map.put(f.event.data, "notify_user_ids", [])}
    before = facts(f)

    assert {:ok, :captured} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(empty)

    assert {:ok, :replayed} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(empty)

    assert {:ok, []} = NotificationStore.page(f.author.id, 10)
    assert {:ok, []} = NotificationStore.page(f.recipient.id, 10)
    assert facts(f) == before
  end

  test "ordinary activity retains its grouping rule after first-publication index changes", f do
    attrs = %{
      user_id: f.recipient.id,
      thread: :post,
      article_id: f.event.resource_id,
      title: "Activity",
      type: :upvote
    }

    assert {:ok, first} = Messaging.send_notice(attrs, f.author)
    assert {:ok, repeated} = Messaging.send_notice(attrs, f.author)
    assert repeated.id == first.id
    assert Repo.aggregate(notices(f), :count) == 1
    assert Repo.get!(Notice, first.id).type == :upvote
  end

  test "ordinary SendNotice cannot bypass event delivery identity for a first publication", f do
    before = facts(f)

    assert {:error, %{reason: :invalid_notice_args}} =
             Messaging.send_notice(
               %{
                 user_id: f.recipient.id,
                 type: :article_published,
                 thread: :post,
                 article_id: f.event.resource_id,
                 title: "No source event"
               },
               f.author
             )

    assert facts(f) == before
  end

  test "ordinary activities require an actor while system request expiry still allows none", f do
    invalid =
      Notice.changeset(%Notice{}, %{
        user_id: f.recipient.id,
        type: :article_published,
        thread: :post,
        article_id: f.event.resource_id,
        title: "Missing actor",
        from_users: [],
        from_users_count: 1
      })

    refute invalid.valid?
    assert Keyword.has_key?(invalid.errors, :from_users)

    expiry =
      Notice.changeset(%Notice{}, %{
        user_id: f.recipient.id,
        type: :result,
        request_type: :community_admin,
        request_id: Ecto.UUID.generate(),
        request_revision: 1,
        event_type: :expired,
        title: "Historical request expiry",
        from_users: [],
        from_users_count: 0
      })

    assert expiry.valid?
    assert {:ok, _} = Repo.insert(expiry)
  end

  defp event(author, recipient_ids, article_id, community_id) do
    original =
      Repo.get_by!(Event, resource_id: article_id, event: "article.first_published_notification")

    %Event{
      id: Ecto.UUID.generate(),
      event: "article.first_published_notification",
      resource_type: "article",
      resource_id: article_id,
      operation_ref: Ecto.UUID.generate(),
      contract_version: 1,
      data: %{
        "article_id" => article_id,
        "community_id" => community_id,
        "community_slug" => "frozen-community",
        "thread" => "post",
        "title" => "Frozen public title",
        "digest" => "Frozen digest",
        "binding_instance_id" => original.data["binding_instance_id"],
        "author_id" => original.data["author_id"],
        "author_name" => author.nickname,
        "author" =>
          author
          |> Embeds.User.from_account_user()
          |> Map.from_struct()
          |> Jason.encode!()
          |> Jason.decode!(),
        "published_by_id" => author.id,
        "occurrence_ref" => Ecto.UUID.generate(),
        "occurred_at" => "2026-12-26T12:00:00Z",
        "notify_user_ids" => recipient_ids
      }
    }
  end

  defp notices(f) do
    from(n in Notice, where: n.article_id == ^f.event.resource_id)
  end

  defp deliveries(event) do
    prefix = "article-first-publication:#{event.id}:%"
    from(d in Dedup, where: like(d.delivery_key, ^prefix))
  end

  defp facts(f) do
    users = from(u in User, where: u.id in ^[f.author.id, f.recipient.id])
    queries = [{Notice, notices(f)}, {Dedup, deliveries(f.event)}, {User, users}]
    Map.new(queries, fn {schema, query} -> {schema, Repo.all(query) |> Map.new(&{&1.id, &1})} end)
  end
end
