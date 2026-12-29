defmodule GroupherServer.Test.CMS.Interactions.AsyncDimensionsTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.{InteractionEvent, ReactionStats}
  alias CMS.Interactions.Projection.AsyncStats
  alias CMS.Interactions.MemberPreviews.AsyncPreview
  alias CMS.Outbox.InteractionDispatcher

  test "Article 和 Comment 各关系独立发布，当前本人 Fact 立即可见" do
    {community, article, _, actor} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    for operation <- [
          fn -> CMS.Interactions.collect(article, actor, Ecto.UUID.generate()) end,
          fn -> CMS.Interactions.emotion(article, :beer, actor, Ecto.UUID.generate()) end,
          fn -> CMS.Interactions.upvote(comment, actor, Ecto.UUID.generate()) end,
          fn -> CMS.Interactions.emotion(comment, :heart, actor, Ecto.UUID.generate()) end
        ] do
      assert {:ok, %{reaction_outcome: :changed}} = operation.()
    end

    assert %{collects_count: 0, viewer_has_collected: true} =
             CMS.Interactions.viewer_state(article, actor)

    assert %{upvotes_count: 0, viewer_has_upvoted: true} =
             CMS.Interactions.viewer_state(comment, actor)

    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 4
    assert {:ok, results} = AsyncStats.run()
    assert Enum.count(results, &(&1.target_ref in [article.id, to_string(comment.id)])) == 4
    assert {:ok, previews} = AsyncPreview.run()
    assert Enum.count(previews, &(&1 == :published)) >= 4

    assert %{collects_count: 1, viewer_has_collected: true} =
             CMS.Interactions.viewer_state(article, actor)

    assert %{upvotes_count: 1, viewer_has_upvoted: true} =
             CMS.Interactions.viewer_state(comment, actor)

    assert 1 ==
             Repo.one!(
               from(s in ReactionStats,
                 where:
                   s.comment_id == ^comment.id and s.type == "emotion" and s.emotion == "heart",
                 select: s.count
               )
             )

    assert 1 ==
             Repo.one!(
               from(s in ReactionStats,
                 where:
                   s.article_id == ^article.id and s.type == "emotion" and s.emotion == "beer",
                 select: s.count
               )
             )

    assert %{target_type: :comment, article_ref: ref} =
             Repo.get_by!(InteractionEvent,
               stable_target_ref: to_string(comment.id),
               type: :emotion
             )

    assert ref == article.id
  end

  test "Blog、Changelog、Doc 点赞与撤销走规范统计" do
    for thread <- [:blog, :changelog, :doc] do
      {_community, article, _, actor} = mock_article(thread)

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())

      assert %{upvotes_count: 0, viewer_has_upvoted: true} =
               CMS.Interactions.viewer_state(article, actor)

      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 1
      assert {:ok, _} = AsyncStats.run()
      assert {:ok, _} = AsyncPreview.run()
      assert %{upvotes_count: 1} = CMS.Interactions.public_state(article)

      assert {:ok, %{reaction_outcome: :changed}} =
               CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())

      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 1
      assert {:ok, _} = AsyncStats.run()

      assert %{upvotes_count: 0, viewer_has_upvoted: false} =
               CMS.Interactions.viewer_state(article, actor)

      assert {:ok, _} = AsyncPreview.run()
    end
  end

  test "已发布及未派发评论互动在删除后均不能复活" do
    {community, article, _, actor} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment(),
        actor,
        Ecto.UUID.generate()
      )

    assert {:ok, _} = CMS.Interactions.upvote(comment, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = AsyncPreview.run()
    assert {:ok, _} = CMS.Interactions.emotion(comment, :heart, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Comments.delete_comment(comment, actor, Ecto.UUID.generate())
    assert {:ok, count} = InteractionDispatcher.dispatch()
    assert count >= 1
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = AsyncPreview.run()
    refute Repo.exists?(from(s in ReactionStats, where: s.comment_id == ^comment.id))

    refute Repo.exists?(
             from(p in CMS.Interactions.Model.MemberPreview, where: p.comment_id == ^comment.id)
           )

    assert %{upvotes_count: 0, viewer_has_upvoted: false} =
             CMS.Interactions.viewer_state(comment, actor)
  end

  test "私人评论查询在公开发布前返回当前 Fact 与已发布同版数据" do
    {community, article, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment(),
        author,
        Ecto.UUID.generate()
      )

    assert {:ok, _} = CMS.Interactions.upvote(comment, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(comment, :heart, actor, Ecto.UUID.generate())

    doc = """
    query Private($article: ArticlePathInput!, $commentInnerIds: [ID!]!) {
      commentViewerStates(article: $article, commentInnerIds: $commentInnerIds) {
        innerId viewerHasUpvoted publishedUpvotesCount publishedViewerHasUpvoted
        emotions { type viewerHasReacted publishedCount publishedViewerHasReacted }
      }
    }
    """

    variables = %{
      article: %{community: community.slug, thread: "POST", innerId: article.inner_id},
      commentInnerIds: [comment.inner_id]
    }

    data = gq_query(simu_conn(:user, actor), doc, variables)

    assert [
             %{
               "viewerHasUpvoted" => true,
               "publishedUpvotesCount" => 0,
               "publishedViewerHasUpvoted" => false,
               "emotions" => emotions
             }
           ] = data

    assert %{
             "viewerHasReacted" => true,
             "publishedCount" => 0,
             "publishedViewerHasReacted" => false
           } = Enum.find(emotions, &(&1["type"] == "HEART"))
  end
end
