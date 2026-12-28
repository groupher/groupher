defmodule GroupherServer.Test.Accounts.InteractionIdentityInboxTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, CMS, Messaging}
  alias CMS.Interactions.Consumers
  alias CMS.Outbox.InteractionDispatcher
  alias Messaging.Model.Notice

  test "身份脱离撤销统一通知并清理历史身份，不重算旧邮箱投影" do
    {_community, article, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)

    assert {:ok, _} =
             Messaging.send_notice(
               %{
                 thread: :post,
                 article_id: article.id,
                 title: article.title,
                 type: :upvote,
                 user_id: author.id
               },
               actor
             )

    legacy_mailbox = Repo.get!(User, author.id).mailbox
    assert legacy_mailbox.unread_notifications_count == 1

    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, [_ | _]} = Consumers.run(:notification)
    assert {:ok, %{entries: [original]}} = Messaging.inbox_page(author.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(author.id)

    assert {:ok, :pass} = Accounts.retire_interaction_identity(actor.id)
    assert {:ok, :pass} = Accounts.retire_interaction_identity(actor.id)
    assert Repo.get!(User, actor.id).interaction_detached_at
    assert {:ok, %{entries: []}} = Messaging.inbox_page(author.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(author.id)

    assert {:error, %{reason: :inbox_unavailable}} =
             Messaging.inbox_detail(author.id, to_string(original.id))

    refute Repo.get_by(Notice, article_id: article.id, user_id: author.id, type: :upvote)
    assert Repo.get!(User, author.id).mailbox == legacy_mailbox
  end
end
