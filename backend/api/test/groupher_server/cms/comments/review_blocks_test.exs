defmodule GroupherServer.Test.CMS.Comments.ReviewBlocksTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.CMS

  alias CMS.Model.{CommentLifecycle, CommentReviewBlock, CommunityAdmin, GlobalPassport}
  alias CMS.Outbox.Event, as: OutboxEvent
  alias CMS.SearchArtiments.Capacity

  test "search capacity counts visible Comment bodies and retains the all-Comment total" do
    {community, article, _attrs, actor} = mock_article(:post)
    before = Capacity.measure().comments

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(article, community),
               mock_comment("Visible for capacity"),
               actor,
               Ecto.UUID.generate()
             )

    {docs_community, doc, _, doc_author} = mock_article(:doc)

    assert {:ok, doc_comment} =
             CMS.Comments.create_comment(
               docs_community,
               :doc,
               article_inner_id(doc, docs_community),
               mock_comment("Visible Doc comment"),
               doc_author,
               Ecto.UUID.generate()
             )

    {:ok, destination} = mock_community(doc_author)

    Repo.insert!(%CMS.Model.ArticleBinding{
      article_id: doc.id,
      community_id: destination.id,
      thread: :doc
    })

    visible = Capacity.measure().comments
    assert visible.searchable == before.searchable + 2
    assert visible.total == before.total + 2
    assert visible.maximum_body_bytes > 0

    for {comment_id, scope} <- [
          {comment.id, "platform"},
          {doc_comment.id, "community:#{docs_community.id}"}
        ] do
      assert {:ok, _} =
               Repo.transact_result(fn ->
                 lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment_id)
                 attrs = restriction_attrs(lifecycle, scope, "capacity")
                 CMS.Comments.Lifecycle.apply_review_block(lifecycle, attrs)
               end)
    end

    restricted = Capacity.measure().comments
    assert restricted.total == visible.total
    assert Map.delete(restricted, :total) == Map.delete(before, :total)
  end

  test "Comment creation persists a current version set without a notification recipient" do
    {community, article, _attrs, author} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(article, community),
               mock_comment("durable mention intent"),
               author,
               Ecto.UUID.generate()
             )

    endpoint =
      Repo.get_by!(CMS.Model.Mentions.Endpoint,
        type: :comment,
        comment_id: comment.id
      )

    refute Repo.get_by(OutboxEvent, event: "mention.notify", resource_id: endpoint.id)

    refute Repo.exists?(
             Ecto.Query.from(edge in CMS.Model.Mentions.Edge,
               where: edge.source_endpoint_id == ^endpoint.id
             )
           )
  end

  test "creating a shared Comment invalidates every current Article binding" do
    {community, article_view, _attrs, author} = mock_article(:post)
    {:ok, destination} = mock_community(author)
    article = Repo.get!(CMS.Model.Article, article_view.id)

    assert {:ok, _binding} =
             Repo.transact_result(fn ->
               CMS.Articles.BindingPersist.mirror(article, destination)
             end)

    command_id = Ecto.UUID.generate()

    assert {:ok, _comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(article_view, community),
               mock_comment("Shared comment"),
               author,
               command_id
             )

    events =
      Repo.all(
        from(event in OutboxEvent,
          where: event.event == "comment.changed" and event.resource_id == ^article.id
        )
      )

    assert MapSet.new(Enum.map(events, & &1.data["community_id"])) ==
             MapSet.new([community.id, destination.id])
  end

  test "database rejects a Community ReviewBlock for an ordinary Comment" do
    {community, article, _attrs, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment("Global restriction only"),
        author,
        Ecto.UUID.generate()
      )

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

    assert {:ok, restriction} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(
                 lifecycle,
                 restriction_attrs(lifecycle, "platform", "global-only")
               )
             end)

    assert_raise Postgrex.Error, fn ->
      Repo.transaction(fn ->
        Repo.update_all(
          from(block in CommentReviewBlock, where: block.id == ^restriction.id),
          set: [community_id: community.id]
        )
      end)
    end
  end

  test "single Comment responses carry summaries and scoped pages filter actual reply rows" do
    {community, article, _article_attrs, parent_author} = mock_article(:post)
    {:ok, reply_author} = db_insert(:user)

    {:ok, parent} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment("visible parent"),
        parent_author,
        Ecto.UUID.generate()
      )

    {:ok, reply} =
      CMS.Comments.reply_comment(
        parent,
        mock_comment("restricted reply"),
        reply_author,
        Ecto.UUID.generate()
      )

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: reply.id)

    assert {:ok, _restriction} =
             Repo.transaction(fn ->
               locked =
                 CommentLifecycle
                 |> where([row], row.id == ^lifecycle.id)
                 |> lock("FOR UPDATE")
                 |> Repo.one()

               case CMS.Comments.Lifecycle.apply_review_block(
                      locked,
                      restriction_attrs(lifecycle, "platform", "hidden-embedded-reply")
                    ) do
                 {:ok, restriction} -> restriction
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert {:ok, public_parent} = CMS.Comments.one_comment(parent.id)
    assert public_parent.replies == []

    assert {:ok, reply_author_parent} = CMS.Comments.one_comment(parent.id, reply_author)
    assert reply_author_parent.replies == []
    assert reply_author_parent.replies_count == 0

    assert {:ok, public_page} =
             CMS.Comments.page(
               :post,
               article.id,
               community.slug,
               %{},
               %{offset: %{page: 1, size: 20, config_revision: 0}},
               :replies
             )

    assert hd(public_page.entries).replies == []

    assert {:ok, author_page} =
             CMS.Comments.page(
               :post,
               article.id,
               community.slug,
               %{},
               %{offset: %{page: 1, size: 20, config_revision: 0}},
               :replies,
               reply_author
             )

    assert Enum.map(hd(author_page.entries).replies, & &1.id) == [reply.id]
  end

  test "only the author can read a Comment under a platform review restriction" do
    {community, article, _article_attrs, author} = mock_article(:post)
    inner_id = article_inner_id(article, community)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        inner_id,
        mock_comment("review-restricted comment"),
        author,
        Ecto.UUID.generate()
      )

    path = %{
      article: %{community: community.slug, thread: :post, inner_id: inner_id},
      inner_id: comment.inner_id
    }

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

    operation_ref = Ecto.UUID.generate()

    assert {:ok, restriction} =
             Repo.transaction(fn ->
               locked =
                 CommentLifecycle
                 |> where([row], row.id == ^lifecycle.id)
                 |> lock("FOR UPDATE")
                 |> Repo.one()

               case CMS.Comments.Lifecycle.apply_review_block(
                      locked,
                      restriction_attrs(lifecycle, "platform", "manual-review", operation_ref)
                    ) do
                 {:ok, restriction} -> restriction
                 {:error, reason} -> Repo.rollback(reason)
               end
             end)

    assert %OutboxEvent{data: effect_data} =
             Repo.get_by!(OutboxEvent,
               event: "article.visibility_changed",
               resource_id: comment.article_id,
               operation_ref: operation_ref
             )

    assert effect_data["community_id"] == community.id
    assert effect_data["thread"] == "post"

    assert {:ok, %{comments_count: 0, comments_participants_count: 0}} =
             CMS.ArticleStats.fetch(:post, comment.article_id)

    assert {:ok, loaded} = CMS.FrontDesk.comment(path, author)
    assert loaded.id == comment.id

    {:ok, platform_reader_user} = db_insert(:user)

    Repo.insert!(
      GlobalPassport.changeset(%GlobalPassport{}, %{
        user_id: platform_reader_user.id,
        permissions: %{"review.platform.read" => true}
      })
    )

    assert {:ok, reviewer_loaded} = CMS.FrontDesk.comment(path, platform_reader_user)
    assert reviewer_loaded.id == comment.id

    {:ok, community_reader_user} = db_insert(:user)

    Repo.insert!(
      CommunityAdmin.changeset(%CommunityAdmin{}, %{
        user_id: community_reader_user.id,
        community_id: community.id,
        permissions: %{"review.read" => true}
      })
    )

    assert {:error, %ErrorCat.Error{reason: :not_exist}} =
             CMS.FrontDesk.comment(path, community_reader_user)

    assert {:error, %ErrorCat.Error{reason: :not_exist}} =
             CMS.FrontDesk.comment(path)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               locked =
                 CommentLifecycle
                 |> where([row], row.id == ^lifecycle.id)
                 |> lock("FOR UPDATE")
                 |> Repo.one()

               CMS.Comments.Lifecycle.end_review_blocks(
                 locked,
                 "platform",
                 [restriction.id],
                 Ecto.UUID.generate(),
                 "review_approved"
               )
             end)

    assert {:ok, %{comments_count: 1, comments_participants_count: 1}} =
             CMS.ArticleStats.fetch(:post, comment.article_id)

    assert {:ok, _loaded} = CMS.FrontDesk.comment(path)
    assert Repo.get!(CommentReviewBlock, restriction.id).version == 2
  end

  defp restriction_attrs(_lifecycle, scope_key, source_ref, operation_ref \\ Ecto.UUID.generate()) do
    %{
      operation_ref: operation_ref,
      scope_key: scope_key,
      type: :manual_hold,
      source_ref: source_ref,
      source: :human,
      applied_at: DateTime.utc_now(:second)
    }
  end
end
