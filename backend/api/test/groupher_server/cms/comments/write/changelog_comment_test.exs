defmodule GroupherServer.Test.CMS.Comments.ChangelogComment do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.Test
  alias Test.PostUpvoteFixture
  alias GroupherServer.CMS
  alias Test.CommentTimeFixture
  alias CMS.Comments.{InteractionResponse, Lifecycle}
  alias CMS.Model.PinnedComment

  @active_period CMS.Artiment.Config.active_period_days()

  @delete_hint Comment.delete_hint()
  @default_comment_meta Embeds.CommentMeta.default_meta()
  @pinned_comment_limit Comment.pinned_comment_limit()

  setup do
    {community, changelog, _, user} = mock_article(:changelog, preload: [author: :user])
    {:ok, user2} = db_insert(:user)
    {:ok, user3} = db_insert(:user)

    {:ok, ~m(community user user2 user3 changelog)a}
  end

  describe "[comments state]" do
    test "can get basic state", ~m(community user changelog)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, state} = CMS.Comments.comments_state(:changelog, changelog.id, nil, community.slug)

      assert state.participants_count == 1
      assert state.total_count == 2

      assert state.participants |> length == 1
      refute Map.has_key?(state, :is_viewer_joined)
    end

    test "can get viewer joined state", ~m(community user changelog)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, state} = CMS.Comments.comments_state(:changelog, changelog.id, user, community.slug)

      assert state.participants_count == 1
      assert state.total_count == 2
      assert state.participants |> length == 1
      refute Map.has_key?(state, :is_viewer_joined)
    end

    test "can get viewer joined state 2", ~m(community user user2 user3 changelog)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user3,
          Ecto.UUID.generate()
        )

      {:ok, state} = CMS.Comments.comments_state(:changelog, changelog.id, user, community.slug)

      assert state.participants_count == 2
      assert state.total_count == 2
      assert state.participants |> length == 2
      refute Map.has_key?(state, :is_viewer_joined)
    end
  end

  describe "[basic article comment]" do
    test "changelog are supported by article comment.", ~m(user community changelog)a do
      {:ok, changelog_comment_1} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, changelog_comment_2} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comments} =
        comment_page(
          :changelog,
          changelog.id,
          %{page: 1, size: 20},
          :replies
        )

      assert exist_in?(changelog_comment_1, comments.entries)
      assert exist_in?(changelog_comment_2, comments.entries)
    end

    test "Changelog creation and replay leave subscriptions and projections intact",
         ~m(user2 changelog community)a do
      assert {:ok, _} = CMS.Communities.Subscriptions.Setup.subscribe(community, user2)

      member =
        Repo.get_by!(CMS.Model.CommunitySubscriber, community_id: community.id, user_id: user2.id)

      {:ok, outsider} = db_insert(:user)

      for actor <- [user2, outsider] do
        command_id = Ecto.UUID.generate()
        body = mock_comment()

        for _ <- 1..2 do
          assert {:ok, _} =
                   CMS.Comments.create_comment(
                     community,
                     :changelog,
                     article_inner_id(changelog, community),
                     body,
                     actor,
                     command_id
                   )
        end

        receipt =
          Repo.get_by!(CMS.Model.CommandReceipt,
            initiator_key: to_string(actor.id),
            command_id: command_id
          )

        refute Repo.get_by(CMS.Outbox.Event,
                 operation_ref: receipt.operation_ref,
                 event: "comment.created"
               )
      end

      assert Repo.get!(CMS.Model.CommunitySubscriber, member.id) == member

      refute Repo.get_by(CMS.Model.CommunitySubscriber,
               community_id: community.id,
               user_id: outsider.id
             )

      site = Repo.get!(CMS.Model.Community, community.id)
      assert site.subscribers_count == 1
      assert site.meta.subscribed_user_ids == [user2.id]

      assert Repo.get!(GroupherServer.Accounts.Model.User, user2.id).subscribed_communities_count ==
               1

      assert Repo.get!(GroupherServer.Accounts.Model.User, outsider.id).subscribed_communities_count ==
               0
    end

    test "comment should have default meta after create", ~m(user changelog community)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      assert comment.meta |> Map.from_struct() |> Map.delete(:id) == @default_comment_meta
    end

    test "a comment by another user updates a recent changelog's activity",
         ~m(community changelog user2)a do
      previous = DateTime.add(DateTime.utc_now(:second), -60, :second)
      CommentTimeFixture.set_article_time!(changelog, previous)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      updated = Repo.get!(CMS.Model.Article, changelog.id)
      assert DateTime.compare(updated.active_at, previous) == :gt
    end

    test "the changelog author's comment keeps its activity timestamp",
         ~m(community changelog)a do
      previous = DateTime.add(DateTime.utc_now(:second), -60, :second)
      CommentTimeFixture.set_article_time!(changelog, previous)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          changelog.author.user,
          Ecto.UUID.generate()
        )

      updated = Repo.get!(CMS.Model.Article, changelog.id)
      assert updated.active_at == previous
    end

    test "a comment by another user keeps an old changelog's activity timestamp",
         ~m(community changelog user2)a do
      active_days = @active_period[:changelog] || @active_period[:default]
      previous = DateTime.add(DateTime.utc_now(:second), -(active_days + 1), :day)
      CommentTimeFixture.set_article_time!(changelog, previous)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      updated = Repo.get!(CMS.Model.Article, changelog.id)
      assert updated.active_at == previous
    end

    test "comment can be updated", ~m(community changelog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, %{comment: updated_comment}} =
        CMS.Comments.update_comment(
          comment,
          mock_comment("updated content"),
          1,
          user,
          Ecto.UUID.generate()
        )

      assert updated_comment.body.html |> String.contains?(~s(updated content</p>))
    end
  end

  describe "[article comment floor]" do
    test "comment will have a floor number after created", ~m(community changelog user)a do
      {:ok, changelog_comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, changelog_comment2} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, changelog_comment} = ORM.find(Comment, changelog_comment.id)

      changelog_comment = %{changelog_comment | request_community_slug: community.slug}

      {:ok, changelog_comment2} = ORM.find(Comment, changelog_comment2.id)

      changelog_comment2 = %{changelog_comment2 | request_community_slug: community.slug}

      assert changelog_comment.floor == 1
      assert changelog_comment2.floor == 2
    end
  end

  describe "[article comment participator for changelog]" do
    test "changelog will have participator after comment created",
         ~m(community changelog user)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, state} =
        CMS.Comments.comments_state(:changelog, changelog.id, nil, community.slug)

      participator = List.first(state.participants)
      assert participator.id == user.id
    end

    test "post participator will not contains same user", ~m(community changelog user)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, state} =
        CMS.Comments.comments_state(:changelog, changelog.id, nil, community.slug)

      assert 1 == length(state.participants)
    end

    test "recent comment user should appear at first of the post participants",
         ~m(community user user2 changelog)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      {:ok, state} =
        CMS.Comments.comments_state(:changelog, changelog.id, nil, community.slug)

      participator = List.first(state.participants)

      assert participator.id == user2.id
    end
  end

  describe "[article comment upvotes]" do
    test "user can upvote a changelog comment", ~m(community changelog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())

      {:ok, comment} = ORM.find(Comment, comment.id, preload: :upvotes)

      comment = %{comment | request_community_slug: community.slug}

      assert 1 == length(comment.upvotes)
      assert List.first(comment.upvotes).user_id == user.id
    end

    test "user can upvote a changelog comment twice is fine", ~m(community user changelog)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())

      {:ok, comment} = ORM.find(Comment, comment.id, preload: :upvotes)

      comment = %{comment | request_community_slug: community.slug}
      assert 1 == length(comment.upvotes)
    end

    test "article author upvote changelog comment will have flag",
         ~m(community changelog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      author_user = changelog.author.user

      CMS.Interactions.upvote(comment, author_user, Ecto.UUID.generate())
      PostUpvoteFixture.project!(community)

      {:ok, comment} = ORM.find(Comment, comment.id, preload: :upvotes)

      comment = %{comment | request_community_slug: community.slug}
      {:ok, comment} = InteractionResponse.one(comment, author_user)
      assert comment.meta.is_article_author_upvoted
    end

    test "user upvote changelog comment marks the viewer in the reaction projection",
         ~m(community changelog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comment} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user)

      assert comment.viewer_has_upvoted
    end

    test "user undo upvote changelog comment clears the viewer reaction projection",
         ~m(community changelog user user2)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
      {:ok, comment} = CMS.Interactions.upvote(comment, user2, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user2)

      assert comment.viewer_has_upvoted
      assert CMS.Interactions.viewer_state(comment, user).viewer_has_upvoted

      {:ok, comment} = CMS.Interactions.undo_upvote(comment, user2, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user2)

      refute comment.viewer_has_upvoted
      assert CMS.Interactions.viewer_state(comment, user).viewer_has_upvoted
    end

    test "user upvote an already-upvoted comment is idempotent", ~m(community user changelog)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
    end

    test "upvote comment should inc the comment's upvotes_count",
         ~m(community changelog user user2)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comment} = ORM.find(Comment, comment.id)

      comment = %{comment | request_community_slug: community.slug}
      assert comment.upvotes_count == 0

      {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(comment, user2, Ecto.UUID.generate())

      {:ok, comment} = ORM.find(Comment, comment.id)

      comment = %{comment | request_community_slug: community.slug}
      PostUpvoteFixture.project!(community)
      {:ok, comment} = InteractionResponse.one(comment, nil)
      assert comment.upvotes_count == 2
    end

    test "user can undo upvote a changelog comment", ~m(community user changelog)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())

      {:ok, comment} = ORM.find(Comment, comment.id, preload: :upvotes)

      comment = %{comment | request_community_slug: community.slug}
      assert 1 == length(comment.upvotes)

      {:ok, comment} = CMS.Interactions.undo_upvote(comment, user, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user)
      assert 0 == comment.upvotes_count
    end

    test "user can undo upvote a changelog comment with no upvote",
         ~m(community user changelog)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comment} = CMS.Interactions.undo_upvote(comment, user, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user)
      assert 0 == comment.upvotes_count

      {:ok, comment} = CMS.Interactions.undo_upvote(comment, user, Ecto.UUID.generate())
      {:ok, comment} = InteractionResponse.one(comment, user)
      assert 0 == comment.upvotes_count
    end

    test "upvote comment should update embeded replies too",
         ~m(community changelog user user2 user3)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, replied_comment} =
        CMS.Comments.reply_comment(parent_comment, mock_comment(), user, Ecto.UUID.generate())

      {:ok, _} = CMS.Interactions.upvote(parent_comment, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(replied_comment, user, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(replied_comment, user2, Ecto.UUID.generate())
      {:ok, _} = CMS.Interactions.upvote(replied_comment, user3, Ecto.UUID.generate())
      PostUpvoteFixture.project!(community)

      filter = %{page: 1, size: 20}

      {:ok, paged_comments} =
        comment_page(:changelog, changelog.id, filter, :replies)

      parent = paged_comments.entries |> List.first()
      reply = parent |> Map.get(:replies) |> List.first()
      assert parent.upvotes_count == 1
      assert reply.upvotes_count == 3

      {:ok, _} = CMS.Interactions.undo_upvote(replied_comment, user2, Ecto.UUID.generate())
      PostUpvoteFixture.project!(community)

      {:ok, paged_comments} =
        comment_page(:changelog, changelog.id, filter, :replies)

      parent = paged_comments.entries |> List.first()
      reply = parent |> Map.get(:replies) |> List.first()
      assert parent.upvotes_count == 1
      assert reply.upvotes_count == 2
    end
  end

  describe "[article comment fold/unfold]" do
    test "user can fold a comment", ~m(community changelog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comment} = ORM.find(Comment, comment.id)

      comment = %{comment | request_community_slug: community.slug}

      assert not comment.is_folded

      {:ok, comment} = CMS.Comments.fold_comment(comment, user)
      {:ok, comment} = ORM.find(Comment, comment.id)
      comment = %{comment | request_community_slug: community.slug}
      assert comment.is_folded

      {:ok, folded} =
        shared_comment_page(
          :changelog,
          changelog.id,
          %{},
          %GroupherServer.Pagi.Params.Offset{page: 1, size: 20}
        )

      assert folded.page_info.total_count == 1
      assert hd(folded.entries).is_folded
    end

    test "user can unfold a comment", ~m(community changelog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Comments.fold_comment(comment, user)
      {:ok, comment} = ORM.find(Comment, comment.id)
      comment = %{comment | request_community_slug: community.slug}

      assert comment.is_folded

      {:ok, _} = CMS.Comments.unfold_comment(comment, user)
      {:ok, comment} = ORM.find(Comment, comment.id)
      comment = %{comment | request_community_slug: community.slug}
      assert not comment.is_folded

      {:ok, folded} =
        shared_comment_page(
          :changelog,
          changelog.id,
          %{},
          %GroupherServer.Pagi.Params.Offset{page: 1, size: 20}
        )

      assert folded.page_info.total_count == 1
      refute hd(folded.entries).is_folded
    end
  end

  describe "[article comment pin/unpin]" do
    test "user can pin a comment", ~m(community user changelog)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comment} = ORM.find(Comment, comment.id)

      comment = %{comment | request_community_slug: community.slug}

      assert not comment.is_pinned

      {:ok, comment} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())
      {:ok, comment} = ORM.find(Comment, comment.id)
      comment = %{comment | request_community_slug: community.slug}

      assert comment.is_pinned

      {:ok, pined_record} = PinnedComment |> ORM.find_by(%{article_id: changelog.id})
      assert pined_record.article_id == changelog.id
    end

    test "user can unpin a comment", ~m(community user changelog)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())
      {:ok, comment} = CMS.Comments.undo_pin_comment(comment, user, Ecto.UUID.generate())

      assert not comment.is_pinned
      assert {:error, _} = PinnedComment |> ORM.find_by(%{comment_id: comment.id})
    end

    test "pinned comments has a limit for each article", ~m(community user changelog)a do
      Enum.each(1..@pinned_comment_limit, fn _ ->
        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :changelog,
            article_inner_id(changelog, community),
            mock_comment(),
            user,
            Ecto.UUID.generate()
          )

        {:ok, _} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())
      end)

      {:ok, extra_comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      assert {:error,
              %ErrorCat.Error{
                reason: :comment_pin_limit,
                details: @pinned_comment_limit
              }} =
               CMS.Comments.pin_comment(extra_comment, user, Ecto.UUID.generate())
    end
  end

  describe "[article comment report/unreport]" do
    #
    # test "user can report a comment", ~m(user changelog)a do
    #   {:ok, comment} = CMS.Comments.create_comment(:changelog, changelog.id, mock_comment(), user, Ecto.UUID.generate())
    #   {:ok, comment} = ORM.find(Comment, comment.id)

    #   {:ok, comment} = ORM.find(Comment, comment.id)
    # end

    #
    # test "user can unreport a comment", ~m(user changelog)a do
    #   {:ok, comment} = CMS.Comments.create_comment(:changelog, changelog.id, mock_comment(), user, Ecto.UUID.generate())
    #   {:ok, comment} = ORM.find(Comment, comment.id)

    #   {:ok, comment} = ORM.find(Comment, comment.id)
    # end
  end

  describe "paged article comments" do
    test "can load paged comments participants of a article", ~m(community user changelog)a do
      total_count = 30
      page_size = 10
      thread = :changelog

      Enum.reduce(1..total_count, [], fn _, acc ->
        {:ok, new_user} = db_insert(:user)

        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :changelog,
            article_inner_id(changelog, community),
            mock_comment(),
            new_user,
            Ecto.UUID.generate()
          )

        acc ++ [comment]
      end)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, results} =
        CMS.Comments.paged_comments_participants(
          thread,
          changelog.id,
          %GroupherServer.Pagi.Params.Offset{page: 1, size: page_size},
          community.slug
        )

      assert %Helper.ORM.Pagi.Page.Offset{} = results
      assert results.total_count == total_count + 1
    end

    test "paged article comments folded flag should be false", ~m(community user changelog)a do
      total_count = 30
      page_number = 1
      page_size = 35

      all_comments =
        Enum.reduce(1..total_count, [], fn _, acc ->
          {:ok, comment} =
            CMS.Comments.create_comment(
              community,
              :changelog,
              article_inner_id(changelog, community),
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )

          acc ++ [comment]
        end)

      {:ok, paged_comments} =
        comment_page(
          :changelog,
          changelog.id,
          %{page: page_number, size: page_size},
          :replies
        )

      random_comment = all_comments |> Enum.at(Enum.random(0..(total_count - 1)))

      assert not random_comment.is_folded

      assert page_number == paged_comments.page_info.page
      assert page_size == paged_comments.page_info.size
      assert total_count == paged_comments.page_info.total_count
    end

    test "paged article comments should contains pinned comments at top position.",
         ~m(community user changelog)a do
      total_count = 20
      page_number = 1
      page_size = 5

      Enum.reduce(1..total_count, [], fn _, acc ->
        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :changelog,
            article_inner_id(changelog, community),
            mock_comment(),
            user,
            Ecto.UUID.generate()
          )

        acc ++ [comment]
      end)

      {:ok, random_comment_1} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, random_comment_2} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, pined_comment_1} =
        CMS.Comments.pin_comment(random_comment_1, user, Ecto.UUID.generate())

      {:ok, pined_comment_2} =
        CMS.Comments.pin_comment(random_comment_2, user, Ecto.UUID.generate())

      {:ok, paged_comments} =
        comment_page(
          :changelog,
          changelog.id,
          %{page: page_number, size: page_size},
          :replies
        )

      assert pined_comment_2.id == List.first(paged_comments.pinned_entries) |> Map.get(:id)
      assert pined_comment_1.id == Enum.at(paged_comments.pinned_entries, 1) |> Map.get(:id)

      assert paged_comments.page_info.total_count == total_count
    end

    test "only page 1 have pinned coments",
         ~m(community user changelog)a do
      total_count = 20
      page_number = 2
      page_size = 5

      Enum.reduce(1..total_count, [], fn _, acc ->
        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :changelog,
            article_inner_id(changelog, community),
            mock_comment(),
            user,
            Ecto.UUID.generate()
          )

        acc ++ [comment]
      end)

      {:ok, random_comment_1} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, random_comment_2} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, pined_comment_1} =
        CMS.Comments.pin_comment(random_comment_1, user, Ecto.UUID.generate())

      {:ok, pined_comment_2} =
        CMS.Comments.pin_comment(random_comment_2, user, Ecto.UUID.generate())

      {:ok, paged_comments} =
        comment_page(
          :changelog,
          changelog.id,
          %{page: page_number, size: page_size},
          :replies
        )

      assert not exist_in?(pined_comment_1, paged_comments.entries)
      assert not exist_in?(pined_comment_2, paged_comments.entries)

      assert paged_comments.page_info.total_count == total_count
    end

    test "can loaded paged folded comment", ~m(community user changelog)a do
      total_count = 10
      page_number = 1
      page_size = 20

      all_folded_comments =
        Enum.reduce(1..total_count, [], fn _, acc ->
          {:ok, comment} =
            CMS.Comments.create_comment(
              community,
              :changelog,
              article_inner_id(changelog, community),
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )

          CMS.Comments.fold_comment(comment, user)

          acc ++ [comment]
        end)

      random_comment_1 = all_folded_comments |> Enum.at(1)
      random_comment_2 = all_folded_comments |> Enum.at(3)
      random_comment_3 = all_folded_comments |> Enum.at(5)

      {:ok, paged_comments} =
        shared_comment_page(
          :changelog,
          changelog.id,
          %{},
          %GroupherServer.Pagi.Params.Offset{page: page_number, size: page_size}
        )

      assert exist_in?(random_comment_1, paged_comments.entries)
      assert exist_in?(random_comment_2, paged_comments.entries)
      assert exist_in?(random_comment_3, paged_comments.entries)

      assert page_number == paged_comments.page_info.page
      assert page_size == paged_comments.page_info.size
      assert total_count == paged_comments.page_info.total_count
    end
  end

  describe "[article comment delete]" do
    test "delete comment still exist in paged list and content is gone",
         ~m(community user changelog)a do
      total_count = 10
      page_number = 1
      page_size = 20

      all_comments =
        Enum.reduce(1..total_count, [], fn _, acc ->
          {:ok, comment} =
            CMS.Comments.create_comment(
              community,
              :changelog,
              article_inner_id(changelog, community),
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )

          acc ++ [comment]
        end)

      random_comment = all_comments |> Enum.at(1)

      {:ok, %{comment: deleted_comment}} =
        CMS.Comments.delete_comment(random_comment, user, Ecto.UUID.generate())

      {:ok, paged_comments} =
        comment_page(
          :changelog,
          changelog.id,
          %{page: page_number, size: page_size},
          :replies
        )

      assert exist_in?(deleted_comment, paged_comments.entries)
      assert {:ok, :deleted} = Lifecycle.state(deleted_comment.id)
      assert deleted_comment.body.plain_text == @delete_hint
    end

    test "delete comment still update article's comments_count field",
         ~m(community user changelog)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, stats} = CMS.ArticleStats.fetch(:changelog, changelog.id)

      assert stats.comments_count == 5

      {:ok, _} = CMS.Comments.delete_comment(comment, user, Ecto.UUID.generate())

      {:ok, stats} = CMS.ArticleStats.fetch(:changelog, changelog.id)
      assert stats.comments_count == 4
    end

    test "delete comment still delete pinned record if needed", ~m(community user changelog)a do
      total_count = 10

      all_comments =
        Enum.reduce(1..total_count, [], fn _, acc ->
          {:ok, comment} =
            CMS.Comments.create_comment(
              community,
              :changelog,
              article_inner_id(changelog, community),
              mock_comment(),
              user,
              Ecto.UUID.generate()
            )

          acc ++ [comment]
        end)

      random_comment = all_comments |> Enum.at(1)

      {:ok, _} = CMS.Comments.pin_comment(random_comment, user, Ecto.UUID.generate())
      {:ok, _} = ORM.find(Comment, random_comment.id)

      {:ok, _} = CMS.Comments.delete_comment(random_comment, user, Ecto.UUID.generate())
      assert {:error, _} = ORM.find(PinnedComment, random_comment.id)
    end
  end

  describe "[article comment info]" do
    test "author of the article comment a comment should have flag",
         ~m(community changelog user2)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      assert not comment.is_article_author

      author_user = changelog.author.user

      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          author_user,
          Ecto.UUID.generate()
        )

      assert comment.is_article_author
    end
  end

  describe "[lock/unlock changelog comment]" do
    test "locked changelog can not be comment", ~m(community user changelog)a do
      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Articles.lock_comments(changelog.id, user, community: community)

      {:error, reason} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      assert reason |> is_error?({{:cms, :gate}, :article_comments_locked})

      {:ok, _} = CMS.Articles.undo_lock_comments(changelog.id, user, community: community)

      {:ok, _} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )
    end

    test "locked changelog can not by reply", ~m(community user changelog)a do
      {:ok, parent_comment} =
        CMS.Comments.create_comment(
          community,
          :changelog,
          article_inner_id(changelog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Comments.reply_comment(parent_comment, mock_comment(), user, Ecto.UUID.generate())

      {:ok, _} = CMS.Articles.lock_comments(changelog.id, user, community: community)

      {:error, reason} =
        CMS.Comments.reply_comment(parent_comment, mock_comment(), user, Ecto.UUID.generate())

      assert reason |> is_error?({{:cms, :gate}, :article_comments_locked})

      {:ok, _} = CMS.Articles.undo_lock_comments(changelog.id, user, community: community)

      {:ok, _} =
        CMS.Comments.reply_comment(parent_comment, mock_comment(), user, Ecto.UUID.generate())
    end
  end

  defp shared_comment_page(thread, article_id, filter, pagi) do
    community =
      Repo.one!(
        from(binding in CMS.Model.ArticleBinding,
          join: community in CMS.Model.Community,
          on: community.id == binding.community_id,
          where: binding.article_id == ^article_id,
          select: community
        )
      )

    CMS.Comments.page(
      thread,
      article_id,
      community.slug,
      filter,
      %{offset: %{page: pagi.page, size: pagi.size, config_revision: 0}},
      :replies
    )
  end
end
