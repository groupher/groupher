defmodule GroupherServer.Test.Mutation.Comments.PostComment do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.Test
  alias Test.PostUpvoteFixture
  alias Accounts.Profiles.ErrorCat, as: ProfileErrorCat
  alias CMS.Gate.ErrorCat, as: GateErrorCat
  alias CMS.Articles.ErrorCat, as: ArticleErrorCat

  defp emotion_entry(emotions, type) do
    Enum.find(emotions || [], &(&1["type"] == String.upcase(to_string(type))))
  end

  setup do
    {community, post, _, user} = mock_article(:post)

    guest_conn = simu_conn(:guest)
    user_conn = simu_conn(:user)
    owner_conn = simu_conn(:user, user)

    {:ok, ~m(user_conn user guest_conn owner_conn community post)a}
  end

  describe "[article comment CRUD]" do
    test "write article comment to a exist post", ~m(community post user_conn)a do
      variables = %{article: article_path(community, post, :post), body: mock_comment()}

      result = user_conn |> gq_mutation(S.Comment.m(:create_comment), variables)

      assert result["comment"]["body"]["html"] |> String.contains?(~s(<p))
      assert result["comment"]["body"]["html"] |> String.contains?(~s(comment))
      assert result["articleStats"]["innerId"] == to_string(article_inner_id(post, community))
      assert result["articleStats"]["commentsRevision"] == 2
    end

    test "returns the same Post comment and stored participant previews on replay",
         ~m(community post user owner_conn)a do
      variables = %{
        article: article_path(community, post, :post),
        body: mock_comment("stored participant preview"),
        commandId: Ecto.UUID.generate()
      }

      mutation = File.read!("sdk/gql/comment/create_comment.gql")
      first = gq_mutation(owner_conn, mutation, variables)

      assert [participant] = first["articleStats"]["commentsParticipants"]
      assert participant["avatar"] == user.avatar

      assert {:ok, :pass} =
               CMS.Snapshot.Cache.put_summaries(
                 %{user.id => %{avatar: "/different-cached-avatar.png"}},
                 :user,
                 nil,
                 []
               )

      assert gq_mutation(owner_conn, mutation, variables) == first
      assert first["articleStats"]["community"] == community.slug
      assert first["articleStats"]["innerId"] == to_string(article_inner_id(post, community))
    end

    test "records a published Post contribution once across command replay and Outbox retry",
         ~m(community post user owner_conn)a do
      command_id = Ecto.UUID.generate()

      variables = %{
        article: article_path(community, post, :post),
        body: mock_comment(),
        commandId: command_id
      }

      mutation = S.Comment.m(:create_comment_with_command_id)
      first = gq_mutation(owner_conn, mutation, variables)
      replay = gq_mutation(owner_conn, mutation, variables)

      assert first["commandId"] == command_id
      assert first["comment"]["innerId"] == replay["comment"]["innerId"]

      assert first["articleStats"]["commentsRevision"] ==
               replay["articleStats"]["commentsRevision"]

      event = Repo.get_by!(CMS.Outbox.Event, event: "comment.post_created", resource_id: post.id)
      assert event.data["record_contribution"]

      # Simulate delivery on the day after the event's original UTC date.
      occurred_at = DateTime.utc_now(:second) |> DateTime.add(-86_400, :second)
      data = Map.put(event.data, "occurred_at", DateTime.to_iso8601(occurred_at))
      event = Repo.update!(Ecto.Changeset.change(event, data: data))
      date = DateTime.to_date(occurred_at)
      schema = GroupherServer.Analysis.Contribution.Model.UserContribute

      refute Repo.get_by(schema, user_id: user.id, date: date)
      refute Repo.get_by(schema, user_id: user.id, date: Helper.Datetime.today())
      assert {:ok, :applied} = CMS.Comments.PostCreated.project(event)
      assert Repo.get_by!(schema, user_id: user.id, date: date).count == 1
      assert {:ok, :already_applied} = CMS.Comments.PostCreated.project(event)
      assert Repo.get_by!(schema, user_id: user.id, date: date).count == 1
    end

    test "login user can reply to a comment", ~m(community post user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        command_id: Ecto.UUID.generate(),
        comment: comment_path(community, post, :post, comment),
        body: mock_comment("reply comment")
      }

      result = user_conn |> gq_mutation(S.Comment.m(:reply_comment), variables)

      assert result["comment"]["body"]["html"] |> String.contains?(~s(<p))
      assert result["comment"]["body"]["html"] |> String.contains?(~s(reply comment))
      assert result["articleStats"]["commentsRevision"] == 3
    end

    test "create retries with one command id return the same comment",
         ~m(community post user_conn)a do
      variables = %{
        article: article_path(community, post, :post),
        body: mock_comment("idempotent create"),
        commandId: Ecto.UUID.generate()
      }

      first = user_conn |> gq_mutation(S.Comment.m(:create_comment_with_command_id), variables)

      replay =
        user_conn |> gq_mutation(S.Comment.m(:create_comment_with_command_id), variables)

      assert replay == first
      assert replay["commandId"] == variables.commandId
      assert replay["comment"]["innerId"] == first["comment"]["innerId"]

      assert replay["articleStats"]["commentsRevision"] ==
               first["articleStats"]["commentsRevision"]

      assert replay["articleStats"]["commentsRevision"] == 2
    end

    test "reply retries with one command id return the same comment",
         ~m(community post user user_conn)a do
      {:ok, parent} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        comment: comment_path(community, post, :post, parent),
        body: mock_comment("idempotent reply"),
        commandId: Ecto.UUID.generate()
      }

      first = user_conn |> gq_mutation(S.Comment.m(:reply_comment_with_command_id), variables)
      replay = user_conn |> gq_mutation(S.Comment.m(:reply_comment_with_command_id), variables)

      assert replay == first
      assert replay["commandId"] == variables.commandId
      assert replay["comment"]["innerId"] == first["comment"]["innerId"]

      assert replay["articleStats"]["commentsRevision"] ==
               first["articleStats"]["commentsRevision"]

      assert replay["articleStats"]["commentsRevision"] == 3
    end

    test "only owner can update a exist comment",
         ~m(community post user guest_conn user_conn owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        command_id: Ecto.UUID.generate(),
        comment: comment_path(community, post, :post, comment),
        body: mock_comment("updated comment")
      }

      assert user_conn
             |> mutation_error?(
               S.Comment.m(:update_comment),
               variables,
               ErrorCat.code(GateErrorCat.permission_denied())
             )

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:update_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )

      result = owner_conn |> gq_mutation(S.Comment.m(:update_comment), variables)

      assert result["comment"]["body"]["html"] |> String.contains?(~s(<p))
      assert result["comment"]["body"]["html"] |> String.contains?(~s(updated comment))
    end

    test "update retries with one command id do not apply the body twice",
         ~m(community post user owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        comment: comment_path(community, post, :post, comment),
        body: mock_comment("idempotent update"),
        commandId: Ecto.UUID.generate()
      }

      first =
        owner_conn |> gq_mutation(S.Comment.m(:update_comment_with_command_id), variables)

      replay =
        owner_conn |> gq_mutation(S.Comment.m(:update_comment_with_command_id), variables)

      assert replay == first
      assert replay["commandId"] == variables.commandId
      assert replay["comment"]["body"]["html"] == first["comment"]["body"]["html"]
      assert replay["comment"]["body"]["html"] |> String.contains?(~s(idempotent update))

      assert replay["articleStats"]["commentsRevision"] ==
               first["articleStats"]["commentsRevision"]
    end

    test "only owner can delete a exist comment",
         ~m(community post user guest_conn user_conn owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment)}

      assert user_conn
             |> mutation_error?(
               S.Comment.m(:delete_comment),
               variables,
               ErrorCat.code(GateErrorCat.permission_denied())
             )

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:delete_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )

      deleted = owner_conn |> gq_mutation(S.Comment.m(:delete_comment), variables)

      assert deleted["comment"]["innerId"] == to_string(comment.inner_id)
    end

    test "delete retries with one command id return the same tombstone and count",
         ~m(community post user owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        comment: comment_path(community, post, :post, comment),
        commandId: Ecto.UUID.generate()
      }

      first =
        owner_conn |> gq_mutation(S.Comment.m(:delete_comment_with_command_id), variables)

      replay =
        owner_conn |> gq_mutation(S.Comment.m(:delete_comment_with_command_id), variables)

      assert replay == first
      assert first["commandId"] == variables.commandId
      assert replay["commandId"] == variables.commandId
      assert replay["comment"]["innerId"] == first["comment"]["innerId"]
      assert first["articleStats"]["commentsRevision"] == 3
      assert replay["articleStats"]["commentsRevision"] == 3

      assert replay["articleStats"]["commentsRevision"] ==
               first["articleStats"]["commentsRevision"]
    end
  end

  describe "[article comment upvote]" do
    test "login user can upvote a exist post comment",
         ~m(community post user guest_conn user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment)}

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:upvote_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )

      result = user_conn |> gq_mutation(S.Comment.m(:upvote_comment), variables)

      assert result["innerId"] == to_string(comment.inner_id)
      assert result["upvotesCount"] == 0
      assert result["viewerHasUpvoted"]
      PostUpvoteFixture.project!(community)
      assert CMS.Interactions.public_state(comment).upvotes_count == 1
    end

    test "login user can undo upvote a exist post comment",
         ~m(community post user guest_conn user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment)}
      user_conn |> gq_mutation(S.Comment.m(:upvote_comment), variables)

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:undo_upvote_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )

      result = user_conn |> gq_mutation(S.Comment.m(:undo_upvote_comment), variables)

      assert result["upvotesCount"] == 0
      assert not result["viewerHasUpvoted"]
    end
  end

  describe "[article comment emotion]" do
    test "login user can emotion to a comment", ~m(community post user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment), emotion: "BEER"}
      comment = user_conn |> gq_mutation(S.Comment.m(:emotion_to_comment), variables)

      assert emotion_entry(comment["emotions"], :beer)["count"] == 0
      assert emotion_entry(comment["emotions"], :beer)["viewerHasReacted"]
    end

    test "comment emotion mutation returns sparse emotion array workflow",
         ~m(community post user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      beer_variables = %{comment: comment_path(community, post, :post, comment), emotion: "BEER"}

      heart_variables = %{
        comment: comment_path(community, post, :post, comment),
        emotion: "HEART"
      }

      comment = user_conn |> gq_mutation(S.Comment.m(:emotion_to_comment), beer_variables)
      assert length(comment["emotions"]) == 1
      assert emotion_entry(comment["emotions"], :beer)["count"] == 0
      assert is_nil(emotion_entry(comment["emotions"], :heart))
      assert is_nil(emotion_entry(comment["emotions"], :popcorn))

      comment = user_conn |> gq_mutation(S.Comment.m(:emotion_to_comment), heart_variables)
      assert length(comment["emotions"]) == 2
      assert emotion_entry(comment["emotions"], :beer)["count"] == 0
      assert emotion_entry(comment["emotions"], :heart)["count"] == 0
      assert emotion_entry(comment["emotions"], :heart)["viewerHasReacted"]
    end

    test "login user can undo emotion to a comment", ~m(community post user owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(comment, :beer, user, Ecto.UUID.generate())

      variables = %{comment: comment_path(community, post, :post, comment), emotion: "BEER"}
      comment = owner_conn |> gq_mutation(S.Comment.m(:undo_emotion_to_comment), variables)

      assert is_nil(emotion_entry(comment["emotions"], :beer))
    end

    test "comment emotion query reads back sparse array after mutation and undo",
         ~m(community post user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      _comment =
        user_conn
        |> gq_mutation(S.Comment.m(:emotion_to_comment), %{
          comment: comment_path(community, post, :post, comment),
          emotion: "BEER"
        })

      _comment =
        user_conn
        |> gq_mutation(S.Comment.m(:emotion_to_comment), %{
          comment: comment_path(community, post, :post, comment),
          emotion: "HEART"
        })

      PostUpvoteFixture.project!(community)

      result =
        user_conn
        |> gq_query(S.Comment.q(:one_comment_emotions), %{
          comment: comment_path(community, post, :post, comment)
        })

      assert length(result["emotions"]) == 2
      assert emotion_entry(result["emotions"], :beer)["count"] == 1
      assert emotion_entry(result["emotions"], :beer)["viewerHasReacted"]
      assert emotion_entry(result["emotions"], :heart)["count"] == 1
      assert is_nil(emotion_entry(result["emotions"], :popcorn))

      _result =
        user_conn
        |> gq_mutation(S.Comment.m(:undo_emotion_to_comment), %{
          comment: comment_path(community, post, :post, comment),
          emotion: "HEART"
        })

      PostUpvoteFixture.project!(community)

      result =
        user_conn
        |> gq_query(S.Comment.q(:one_comment_emotions), %{
          comment: comment_path(community, post, :post, comment)
        })

      assert length(result["emotions"]) == 1
      assert emotion_entry(result["emotions"], :beer)["count"] == 1
      assert is_nil(emotion_entry(result["emotions"], :heart))
    end

    test "emotion is rejected when disabled by dashboard thread settings",
         ~m(community post user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} =
        CMS.Dashboard.update(
          community,
          :thread_emotions,
          %{
            post_comment: [:heart]
          },
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment), emotion: "BEER"}

      assert user_conn
             |> mutation_error?(
               S.Comment.m(:emotion_to_comment),
               variables,
               ErrorCat.code(ArticleErrorCat.emotion_not_allowed())
             )
    end
  end

  describe "[article comment lock/unlock]" do
    test "can lock a post's comment", ~m(community post)a do
      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        }
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"post.lock_comment" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      result = rule_conn |> gq_mutation(S.Article.m(:lock_comment, :post), variables)

      assert result["innerId"] == to_string(article_inner_id(post, community))

      post = Repo.get!(CMS.Model.Article, post.id)
      assert post.comments_locked
    end

    test "unauth user fails", ~m(guest_conn community post)a do
      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        }
      }

      assert guest_conn
             |> mutation_error?(
               S.Article.m(:lock_comment, :post),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end

    test "can undo lock a post's comment", ~m(community post user)a do
      {:ok, _} = CMS.Articles.lock_comments(post.id, user, community: community)
      {:ok, post} = read_article(community, :post, article_inner_id(post, community))
      assert post.comments_locked

      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        }
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"post.undo_lock_comment" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      result = rule_conn |> gq_mutation(S.Article.m(:unlock_comment, :post), variables)

      assert result["innerId"] == to_string(article_inner_id(post, community))

      {:ok, post} = read_article(community, :post, article_inner_id(post, community))
      assert not post.comments_locked
    end

    test "unauth user undo fails", ~m(guest_conn community post)a do
      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(post, community),
          community: community.slug,
          thread: "POST"
        }
      }

      assert guest_conn
             |> mutation_error?(
               S.Article.m(:unlock_comment, :post),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end
  end

  describe "[article comment pin/unPin]" do
    test "can pin a post's comment", ~m(owner_conn community post user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment)}
      result = owner_conn |> gq_mutation(S.Comment.m(:pin_comment), variables)

      assert result["innerId"] == to_string(comment.inner_id)
      assert result["isPinned"]
    end

    test "unauth user fails", ~m(guest_conn community post user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, post, :post, comment)}

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:pin_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end

    test "can undo pin a post's comment", ~m(owner_conn community post user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())

      variables = %{comment: comment_path(community, post, :post, comment)}
      result = owner_conn |> gq_mutation(S.Comment.m(:undo_pin_comment), variables)

      assert result["innerId"] == to_string(comment.inner_id)
      assert not result["isPinned"]
    end

    test "unauth user undo fails", ~m(guest_conn community post user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())
      variables = %{comment: comment_path(community, post, :post, comment)}

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:undo_pin_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end
  end
end
