defmodule GroupherServer.Test.CMS.Comments.PostCommentEmotions do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.{CMS, Test}
  alias Test.PostUpvoteFixture
  alias Test.MemberPreviewFixture
  alias CMS.Comments.InteractionResponse
  alias CMS.Model.CommentUserEmotion

  @default_emotions Embeds.CommentEmotion.default_persisted_emotions()

  setup do
    {community, post, _, user} = mock_article(:post)
    {:ok, user2} = db_insert(:user)
    {:ok, user3} = db_insert(:user)

    {:ok, ~m(community post user user2 user3)a}
  end

  describe "[emotion in paged article comment]" do
    test "login user should get viewer reacted status", ~m(community post user)a do
      total_count = 0
      page_number = 1
      page_size = 20

      all_comment =
        Enum.reduce(0..total_count, [], fn _, acc ->
          {:ok, comment} =
            CMS.Comments.create_comment(
              community,
              :post,
              article_inner_id(post, community),
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )

          acc ++ [comment]
        end)

      first_comment = List.first(all_comment)

      {:ok, _} = CMS.Interactions.emotion(first_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(first_comment, :beer, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(first_comment, :popcorn, user, Ecto.UUID.generate())

      read_target = fn ->
        {:ok, paged_comments} =
          comment_page(
            :post,
            post.id,
            %{page: page_number, size: page_size},
            :replies,
            user
          )

        Enum.find(paged_comments.entries, &(&1.id == first_comment.id))
      end

      PostUpvoteFixture.project!(community)
      target = read_target.()
      assert target.emotions.downvote_count == 1
      assert target.emotions.viewer_has_downvoteed

      assert target.emotions.beer_count == 1
      assert target.emotions.viewer_has_beered

      assert target.emotions.popcorn_count == 1
      assert target.emotions.viewer_has_popcorned
      assert target.emotions.latest_downvote_users == []

      MemberPreviewFixture.refresh_emotions!(first_comment)
      target = read_target.()
      assert user_exist_in?(user, target.emotions.latest_downvote_users)
      assert user_exist_in?(user, target.emotions.latest_beer_users)
      assert user_exist_in?(user, target.emotions.latest_popcorn_users)
    end

    test "reacted comment should return valid viewer_has status",
         ~m(community post user user2)a do
      total_count = 3

      all_comment =
        Enum.reduce(0..total_count, [], fn _, acc ->
          {:ok, comment} =
            CMS.Comments.create_comment(
              community,
              :post,
              article_inner_id(post, community),
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )

          acc ++ [comment]
        end)

      first_comment = List.first(all_comment)

      {:ok, _} = CMS.Interactions.emotion(first_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(first_comment, :beer, user2, Ecto.UUID.generate())
      {:ok, comment} = CMS.Interactions.emotion(first_comment, :beer, user, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user)

      assert comment.emotions.viewer_has_downvoteed == true
      assert comment.emotions.viewer_has_beered == true
    end

    test "nested reply should have viewer emotion status in replies mode",
         ~m(community post user)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, reply_comment} =
        CMS.Comments.reply_comment(
          parent_comment,
          mock_comment("reply_content"),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(reply_comment, :downvote, user, Ecto.UUID.generate())

      filter = %{page: 1, size: 10}

      {:ok, %{entries: entries}} =
        comment_page(:post, post.id, filter, :replies, user)

      parent = entries |> List.first()
      parent_emotion = parent |> Map.get(:emotions)
      reply_emotion = parent |> Map.get(:replies) |> List.first() |> Map.get(:emotions)

      assert parent_emotion.viewer_has_downvoteed
      assert reply_emotion.viewer_has_downvoteed
    end

    # pls uncomment the comment_emotion:L56
    # test "should subscribe community if need", ~m(post user user2)a do
    #   {:error, _subscriber} =
    #     ORM.find_by(CommunitySubscriber, %{
    #       community_id: community.id,
    #       user_id: user.id
    #     })

    #   {:ok, comment} = CMS.Comments.create_comment(:post, post.id, mock_comment(), user, Ecto.UUID.generate())
    #   {:ok, _} = CMS.Interactions.emotion(comment, :downvote, user, Ecto.UUID.generate())

    #   {:ok, subscriber} =
    #     ORM.find_by(CommunitySubscriber, %{
    #       community_id: community.id,
    #       user_id: user.id
    #     })

    #   assert subscriber.user_id === user.id
    #   assert subscriber.community_id === community.id
    # end
  end

  describe "[basic article comment emotion]" do
    test "comment has default emotions after created", ~m(community post user)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, parent_comment} = ORM.find(Comment, parent_comment.id)

      parent_comment = %{parent_comment | request_community_slug: community.slug}

      emotions = parent_comment.emotions |> Map.from_struct() |> Map.delete(:id)
      assert @default_emotions == emotions
    end

    test "can make emotion to comment", ~m(community post user user2)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user2, Ecto.UUID.generate())

      PostUpvoteFixture.project!(community)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)
      emotions = parent_comment.emotions

      assert emotions.downvote_count == 2
      assert emotions.viewer_has_downvoteed
      assert emotions.latest_downvote_users == []

      MemberPreviewFixture.refresh_emotions!(parent_comment)
      {:ok, %{emotions: emotions}} = InteractionResponse.one(parent_comment, user)
      assert user_exist_in?(user, emotions.latest_downvote_users)
      assert user_exist_in?(user2, emotions.latest_downvote_users)
    end

    test "can undo emotion to comment", ~m(community post user user2)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user2, Ecto.UUID.generate())

      PostUpvoteFixture.project!(community)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)
      emotions = parent_comment.emotions

      assert emotions.downvote_count == 2
      assert emotions.viewer_has_downvoteed
      assert emotions.latest_downvote_users == []

      MemberPreviewFixture.refresh_emotions!(parent_comment)
      {:ok, %{emotions: emotions}} = InteractionResponse.one(parent_comment, user)
      assert user_exist_in?(user, emotions.latest_downvote_users)
      assert user_exist_in?(user2, emotions.latest_downvote_users)

      {:ok, _} =
        CMS.Interactions.undo_emotion(parent_comment, :downvote, user, Ecto.UUID.generate())

      {:ok, _} =
        CMS.Interactions.undo_emotion(parent_comment, :downvote, user2, Ecto.UUID.generate())

      PostUpvoteFixture.project!(community)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)
      emotions = parent_comment.emotions
      assert emotions.downvote_count == 0
      refute emotions.viewer_has_downvoteed
      assert user_exist_in?(user, emotions.latest_downvote_users)

      MemberPreviewFixture.refresh_emotions!(parent_comment)
      {:ok, %{emotions: emotions}} = InteractionResponse.one(parent_comment, user)
      assert not user_exist_in?(user, emotions.latest_downvote_users)
      assert not user_exist_in?(user2, emotions.latest_downvote_users)
    end

    test "same user make same emotion to same comment.", ~m(community post user)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())

      PostUpvoteFixture.project!(community)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)

      assert parent_comment.emotions.downvote_count == 1
      assert parent_comment.emotions.viewer_has_downvoteed

      MemberPreviewFixture.refresh_emotions!(parent_comment)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)
      assert user_exist_in?(user, parent_comment.emotions.latest_downvote_users)
    end

    test "same user different emotions create one record per emotion",
         ~m(community post user)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :heart, user, Ecto.UUID.generate())

      {:ok, parent_comment} = ORM.find(Comment, parent_comment.id)

      parent_comment = %{parent_comment | request_community_slug: community.slug}

      records =
        Repo.all(
          from(e in CommentUserEmotion,
            where: e.comment_id == ^parent_comment.id and e.user_id == ^user.id
          )
        )

      assert Enum.sort(Enum.map(records, & &1.emotion)) == ["downvote", "heart"]

      {:ok, _downvote_record} =
        ORM.find_by(CommentUserEmotion, %{
          comment_id: parent_comment.id,
          user_id: user.id,
          emotion: "downvote"
        })

      {:ok, _heart_record} =
        ORM.find_by(CommentUserEmotion, %{
          comment_id: parent_comment.id,
          user_id: user.id,
          emotion: "heart"
        })
    end

    test "undo missing emotion does not create empty record", ~m(community post user)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Interactions.undo_emotion(parent_comment, :downvote, user, Ecto.UUID.generate())

      {:error, _} =
        ORM.find_by(CommentUserEmotion, %{
          comment_id: parent_comment.id,
          user_id: user.id,
          emotion: "downvote"
        })
    end

    test "different user can make same emotions on same comment",
         ~m(community post user user2 user3)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :beer, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :beer, user2, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :beer, user3, Ecto.UUID.generate())

      PostUpvoteFixture.project!(community)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)
      emotions = parent_comment.emotions

      assert emotions.beer_count == 3
      assert emotions.viewer_has_beered

      MemberPreviewFixture.refresh_emotions!(parent_comment)
      {:ok, %{emotions: emotions}} = InteractionResponse.one(parent_comment, user)
      assert user_exist_in?(user, emotions.latest_beer_users)
      assert user_exist_in?(user2, emotions.latest_beer_users)
      assert user_exist_in?(user3, emotions.latest_beer_users)
    end

    test "same user can make different emotions on same comment", ~m(community post user)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :downvote, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :beer, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :heart, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.emotion(parent_comment, :orz, user, Ecto.UUID.generate())

      PostUpvoteFixture.project!(community)
      {:ok, parent_comment} = InteractionResponse.one(parent_comment, user)
      emotions = parent_comment.emotions

      assert emotions.downvote_count == 1
      assert emotions.beer_count == 1
      assert emotions.heart_count == 1
      assert emotions.orz_count == 1
      assert emotions.pill_count == 0
      assert emotions.biceps_count == 0
      assert emotions.confused_count == 0
      assert emotions.viewer_has_downvoteed
      assert emotions.viewer_has_beered
      assert emotions.viewer_has_hearted
      assert emotions.viewer_has_orzed

      MemberPreviewFixture.refresh_emotions!(parent_comment)
      {:ok, %{emotions: emotions}} = InteractionResponse.one(parent_comment, user)
      assert user_exist_in?(user, emotions.latest_downvote_users)
      assert user_exist_in?(user, emotions.latest_beer_users)
      assert user_exist_in?(user, emotions.latest_heart_users)
      assert user_exist_in?(user, emotions.latest_orz_users)
      assert not user_exist_in?(user, emotions.latest_pill_users)
      assert not user_exist_in?(user, emotions.latest_biceps_users)
      assert not user_exist_in?(user, emotions.latest_confused_users)
    end
  end
end
