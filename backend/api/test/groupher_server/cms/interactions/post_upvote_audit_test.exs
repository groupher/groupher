Code.require_file("../../scenarios/system/interactions/post-upvote-notices.exs", File.cwd!())

defmodule GroupherServer.Test.CMS.Interactions.PostUpvoteAuditTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Jobs, Messaging}
  alias CMS.Interactions.Consumers
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Outbox.{Event, InteractionDispatcher}
  alias PostUpvoteAudit.Notices

  test "the hosted audit verifies publication audience, vote readback and original withdrawal" do
    {community, article, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)

    publish =
      Repo.get_by!(Event, event: "article.first_published_notification", resource_id: article.id)

    assert [_ | _] = publish.data["notify_user_ids"]

    assert {:ok, :pass} =
             Jobs.CMSOutboxArticle.perform(%Oban.Job{
               args: %{"event_id" => publish.id},
               attempt: 1,
               max_attempts: 8
             })

    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    deliver()
    add = Repo.get_by!(InteractionEvent, article_ref: article.id, type: :upvote, action: :add)
    assert :ok = Notices.verify(article.id, community.id, author.id, add, nil)
    assert {:ok, []} = Consumers.run(:notification)
    assert :ok = Notices.verify(article.id, community.id, author.id, add, nil)

    assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
    deliver()

    remove =
      Repo.get_by!(InteractionEvent, article_ref: article.id, type: :upvote, action: :remove)

    assert :ok = Notices.verify(article.id, community.id, author.id, add, remove)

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

    assert {:error, :legacy_notice_present} =
             Notices.verify(article.id, community.id, author.id, add, remove)
  end

  defp deliver do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, [_ | _]} = Consumers.run(:notification)
  end
end
