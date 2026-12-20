defmodule GroupherServer.Test.CMS.Interactions.AsyncEffectsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging, Repo}
  alias Accounts.Model.Achievement
  alias Messaging.Model.{Notice, NoticeActor}
  alias CMS.Interactions.Consumers.{Effects, Publications}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Outbox.InteractionDispatcher
  alias CMS.SearchArtiments.Model.DocumentKey

  test "真实点赞的成就和通知各自确认，发布后的外部键及缓存意图独立收敛" do
    {_community, post, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, 1} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Effects.run(:achievement)
    assert Repo.get_by!(Achievement, user_id: author.id).articles_upvotes_count == 1
    assert {:ok, _} = Effects.run(:notification)
    notice = Repo.get_by!(Notice, user_id: author.id, article_id: post.id, type: :upvote)
    assert notice.from_users_count == 1

    assert Repo.exists?(
             from(a in NoticeActor, where: a.notice_id == ^notice.id and a.user_id == ^actor.id)
           )

    assert 2 ==
             Repo.aggregate(
               from(t in ConsumerTodo,
                 where:
                   t.target_ref == ^post.id and t.consumer in ["achievement", "notification"] and
                     t.status == :done
               ),
               :count
             )

    assert {:ok, _} = Effects.run(:achievement)
    assert {:ok, _} = Effects.run(:notification)
    assert Repo.get_by!(Achievement, user_id: author.id).articles_upvotes_count == 1
    assert Repo.get!(Notice, notice.id).from_users_count == 1

    assert {:ok, _} = Effects.run(:ticket)
    assert %{status: :done} = Repo.get_by!(ConsumerTodo, target_ref: post.id, consumer: "ticket")
    assert {:ok, [_]} = AsyncStats.publish([post.id])
    assert {:ok, _} = Publications.run(:search)
    assert {:ok, _} = Publications.run(:cache)

    assert %{requested: 1, applied: 1} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "search")

    assert %{requested: 1, applied: 1} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "cache")

    assert [%{latest_document_revision: 1, confirmed_revision: 1, deleted: false}] =
             Repo.all(from(k in DocumentKey, where: k.resource_identity == ^post.id))

    Repo.update_all(from(k in DocumentKey, where: k.resource_identity == ^post.id),
      set: [updated_at: DateTime.add(DateTime.utc_now(:second), -301, :second)]
    )

    assert {:ok, _} = Publications.enqueue_due_reconciliations()

    assert %{requested: 2, applied: 1} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "search")

    assert {:ok, _} = Publications.run(:search)

    assert %{requested: 2, applied: 2} =
             Repo.get_by!(ConsumerProgress, target_ref: post.id, consumer: "search")

    assert [%{latest_document_revision: 2, confirmed_revision: 2}] =
             Repo.all(from(k in DocumentKey, where: k.resource_identity == ^post.id))
  end

  test "同一收件人的通知头像保持有界并精确去重成员" do
    {_community, post, _, author} = mock_article(:post)

    for _ <- 1..7 do
      {:ok, actor} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    end

    assert {:ok, 7} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Effects.run(:notification)
    notice = Repo.get_by!(Notice, user_id: author.id, article_id: post.id, type: :upvote)
    assert length(notice.from_users) == 5
    assert notice.from_users_count == 7
    assert Repo.aggregate(from(a in NoticeActor, where: a.notice_id == ^notice.id), :count) == 7
  end

  test "Ticket 已绑定来源的点赞追加可靠反馈意图并按当前事实收敛" do
    {community, post, _, _author} = mock_article(:post)
    {:ok, admin} = db_insert(:user)
    {:ok, actor} = db_insert(:user)

    grant_community_permissions(
      community,
      admin,
      ~w(ticket.create ticket.link_source ticket.read_internal ticket.update ticket.transition ticket.assign ticket.manage_case ticket.manage_visibility)
    )

    assert {:ok, ticket} =
             CMS.Tickets.create_from_post(
               community,
               post.id,
               %{title: "Async feedback", digest: "Fixture"},
               admin,
               Ecto.UUID.generate()
             )

    assert {:ok, draft} = CMS.Tickets.internal_ticket(community, ticket.id, admin)

    assert {:ok, _} =
             CMS.Tickets.publish(
               community,
               ticket.id,
               "Reviewed",
               draft.working_copy_revision,
               draft.lifecycle_version,
               draft.workflow_version,
               admin,
               Ecto.UUID.generate(),
               draft.publication_preview
             )

    drain_ticket(community.id)

    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, 1} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Effects.run(:ticket)
    assert {:ok, [_]} = AsyncStats.publish([post.id])
    drain_ticket(community.id)
    assert {:ok, feedback} = CMS.Tickets.post_feedback(community, post.id)
    assert feedback.metrics.upvotes == 1
  end

  defp grant_community_permissions(community, user, permissions) do
    grants = Map.new(permissions, &{&1, true})

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: user.id,
      community_id: community.id,
      permissions: grants
    })
    |> Repo.insert!()
  end

  defp drain_ticket(community_id) do
    alias CMS.Tickets.{InteractionIntents, Model.InteractionIntent}

    for id <-
          Repo.all(
            from(c in InteractionIntent,
              where: c.community_id == ^community_id,
              order_by: c.id,
              select: c.id
            )
          ) do
      assert {:ok, _} = InteractionIntents.consume(community_id, id)
    end
  end
end
