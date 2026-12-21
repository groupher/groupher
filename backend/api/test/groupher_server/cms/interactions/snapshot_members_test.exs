defmodule GroupherServer.Test.CMS.Interactions.SnapshotMembersTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.ArticleUpvote
  alias CMS.Interactions.Model.{ReactionStats, MemberPreview}
  alias CMS.Interactions.{MemberPreviews, Projection.AsyncStats}
  alias CMS.Outbox.InteractionDispatcher

  test "RX-02 RX-04 upvote, emotion and collect replenish the fifth effective participant" do
    {_community, article, _, _} = mock_article(:post)

    users =
      for _ <- 1..7 do
        {:ok, user} = db_insert(:user)
        user
      end

    for user <- users do
      assert {:ok, _} = CMS.Interactions.upvote(article, user, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(article, :beer, user, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.collect(article, user, Ecto.UUID.generate())
    end

    outside = hd(users)
    assert {:ok, _} = CMS.Interactions.undo_upvote(article, outside, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_emotion(article, :beer, outside, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_collect(article, outside, Ecto.UUID.generate())
    newest = List.last(users)
    assert {:ok, _} = CMS.Interactions.upvote(article, newest, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(article, newest, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_emotion(article, :beer, newest, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_collect(article, newest, Ecto.UUID.generate())
    expected = users |> Enum.drop(1) |> Enum.drop(-1) |> Enum.reverse() |> Enum.map(& &1.id)

    publish()

    for {type, emotion} <- [{"upvote", "fixed"}, {"collect", "fixed"}, {"emotion", "beer"}] do
      assert_dimension(:article_id, article.id, type, emotion, expected)
    end
  end

  test "RX-02 Comment reactions use the same bounded replenishment" do
    {community, article, _, author} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article.inner_id,
        mock_comment(),
        author,
        Ecto.UUID.generate()
      )

    users =
      for _ <- 1..7 do
        {:ok, user} = db_insert(:user)
        assert {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
        assert {:ok, _} = CMS.Interactions.emotion(comment, :heart, user, Ecto.UUID.generate())
        user
      end

    outside = hd(users)
    assert {:ok, _} = CMS.Interactions.undo_upvote(comment, outside, Ecto.UUID.generate())

    assert {:ok, _} =
             CMS.Interactions.undo_emotion(comment, :heart, outside, Ecto.UUID.generate())

    newest = List.last(users)
    assert {:ok, _} = CMS.Interactions.undo_upvote(comment, newest, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_emotion(comment, :heart, newest, Ecto.UUID.generate())
    expected = users |> Enum.drop(1) |> Enum.drop(-1) |> Enum.reverse() |> Enum.map(& &1.id)

    publish()
    assert_dimension(:comment_id, comment.id, "upvote", "fixed", expected)
    assert_dimension(:comment_id, comment.id, "emotion", "heart", expected)
  end

  test "CNT-04 丢失公开统计不丢权威 Fact，撤销和异步修复后收敛" do
    {_community, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    publish()

    Repo.delete_all(
      from(s in ReactionStats, where: s.article_id == ^article.id and s.type == "upvote")
    )

    assert {:error, _} = CMS.Interactions.public_state(article)

    assert {:ok, %{reaction_outcome: :changed}} =
             CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())

    refute Repo.exists?(
             from(f in ArticleUpvote,
               where: f.article_id == ^article.id and f.user_id == ^actor.id
             )
           )

    publish()
    assert %{upvotes_count: 0} = CMS.Interactions.public_state(article)
  end

  defp publish do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = MemberPreviews.run()
  end

  defp assert_dimension(target, id, type, emotion, expected) do
    selector =
      dynamic([s], field(s, ^target) == ^id and s.type == ^type and s.emotion == ^emotion)

    assert length(expected) ==
             Repo.one!(from(s in ReactionStats, where: ^selector, select: s.count))

    assert expected == Repo.one!(from(p in MemberPreview, where: ^selector, select: p.members))
  end
end
