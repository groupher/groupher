defmodule GroupherServer.Test.Mutation.Comments.BlogComment do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.Test
  alias Test.PostUpvoteFixture
  alias Accounts.Profiles.ErrorCat, as: ProfileErrorCat

  defp emotion_entry(emotions, type) do
    Enum.find(emotions || [], &(&1["type"] == String.upcase(to_string(type))))
  end

  setup do
    {community, blog, _, user} = mock_article(:blog)

    guest_conn = simu_conn(:guest)
    user_conn = simu_conn(:user)
    owner_conn = simu_conn(:user, user)

    {:ok, ~m(user_conn user guest_conn owner_conn community blog)a}
  end

  describe "[article comment CRUD]" do
    test "write article comment to a exist blog", ~m(community blog user_conn)a do
      variables = %{article: article_path(community, blog, :blog), body: mock_comment()}

      result = user_conn |> gq_mutation(S.Comment.m(:create_comment), variables)

      assert result["comment"]["body"]["html"] |> String.contains?(~s(<p))
      assert result["comment"]["body"]["html"] |> String.contains?(~s(comment))
      assert result["articleStats"]["innerId"] == to_string(article_inner_id(blog, community))
      assert result["articleStats"]["commentsRevision"] == 2
    end

    test "login user can reply to a comment", ~m(community blog user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        comment: comment_path(community, blog, :blog, comment),
        body: mock_comment("reply comment")
      }

      result = user_conn |> gq_mutation(S.Comment.m(:reply_comment), variables)

      assert result["comment"]["body"]["html"] |> String.contains?(~s(<p))
      assert result["comment"]["body"]["html"] |> String.contains?(~s(reply comment))
      assert result["articleStats"]["commentsRevision"] == 3
    end

    test "only owner can update a exist comment",
         ~m(community blog user guest_conn user_conn owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{
        comment: comment_path(community, blog, :blog, comment),
        body: mock_comment("updated comment")
      }

      assert user_conn
             |> mutation_error?(
               S.Comment.m(:update_comment),
               variables,
               ErrorCat.code(CMS.Gate.ErrorCat.permission_denied())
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

    test "returns a stable error code for a stale comment body version",
         ~m(community blog user owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      assert owner_conn
             |> mutation_error?(
               S.Comment.m(:update_comment),
               %{
                 comment: comment_path(community, blog, :blog, comment),
                 body: mock_comment("stale updated comment"),
                 expectedVersion: 0
               },
               ErrorCat.code(CMS.ErrorCat.comment_body_version_conflict())
             )
    end

    test "only owner can delete a exist comment",
         ~m(community blog user guest_conn user_conn owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, blog, :blog, comment)}

      assert user_conn
             |> mutation_error?(
               S.Comment.m(:delete_comment),
               variables,
               ErrorCat.code(CMS.Gate.ErrorCat.permission_denied())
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
  end

  describe "[article comment upvote]" do
    test "login user can upvote a exist blog comment",
         ~m(community blog user guest_conn user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, blog, :blog, comment)}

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

    test "login user can undo upvote a exist blog comment",
         ~m(community blog user guest_conn user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, blog, :blog, comment)}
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
    test "login user can emotion to a comment", ~m(community blog user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, blog, :blog, comment), emotion: "BEER"}
      comment = user_conn |> gq_mutation(S.Comment.m(:emotion_to_comment), variables)

      assert emotion_entry(comment["emotions"], :beer)["count"] == 0
      assert emotion_entry(comment["emotions"], :beer)["viewerHasReacted"]
    end

    test "comment emotion mutation returns sparse emotion array workflow",
         ~m(community blog user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      comment_path = comment_path(community, blog, :blog, comment)

      comment =
        user_conn
        |> gq_mutation(S.Comment.m(:emotion_to_comment), %{comment: comment_path, emotion: "BEER"})

      assert length(comment["emotions"]) == 1
      assert emotion_entry(comment["emotions"], :beer)["count"] == 0
      assert is_nil(emotion_entry(comment["emotions"], :heart))

      comment =
        user_conn
        |> gq_mutation(S.Comment.m(:emotion_to_comment), %{
          comment: comment_path,
          emotion: "HEART"
        })

      assert length(comment["emotions"]) == 2
      assert emotion_entry(comment["emotions"], :beer)["count"] == 0
      assert emotion_entry(comment["emotions"], :heart)["count"] == 0
    end

    test "login user can undo emotion to a comment", ~m(community blog user owner_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Interactions.emotion(comment, :beer, user, Ecto.UUID.generate())

      variables = %{comment: comment_path(community, blog, :blog, comment), emotion: "BEER"}
      comment = owner_conn |> gq_mutation(S.Comment.m(:undo_emotion_to_comment), variables)

      assert is_nil(emotion_entry(comment["emotions"], :beer))
    end

    test "comment emotion query reads back sparse array after mutation and undo",
         ~m(community blog user user_conn)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      comment_path = comment_path(community, blog, :blog, comment)

      _comment =
        user_conn
        |> gq_mutation(S.Comment.m(:emotion_to_comment), %{comment: comment_path, emotion: "BEER"})

      _comment =
        user_conn
        |> gq_mutation(S.Comment.m(:emotion_to_comment), %{
          comment: comment_path,
          emotion: "HEART"
        })

      PostUpvoteFixture.project!(community)

      result = user_conn |> gq_query(S.Comment.q(:one_comment_emotions), %{comment: comment_path})
      assert length(result["emotions"]) == 2
      assert emotion_entry(result["emotions"], :beer)["count"] == 1
      assert emotion_entry(result["emotions"], :heart)["count"] == 1

      _result =
        user_conn
        |> gq_mutation(S.Comment.m(:undo_emotion_to_comment), %{
          comment: comment_path,
          emotion: "HEART"
        })

      PostUpvoteFixture.project!(community)

      result = user_conn |> gq_query(S.Comment.q(:one_comment_emotions), %{comment: comment_path})
      assert length(result["emotions"]) == 1
      assert emotion_entry(result["emotions"], :beer)["count"] == 1
      assert is_nil(emotion_entry(result["emotions"], :heart))
    end
  end

  describe "[article comment lock/unlock]" do
    test "can lock a blog's comment", ~m(community blog)a do
      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        }
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"blog.lock_comment" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      result = rule_conn |> gq_mutation(S.Article.m(:lock_comment, :blog), variables)

      assert result["innerId"] == to_string(article_inner_id(blog, community))

      blog = Repo.get!(CMS.Model.Article, blog.id)
      assert blog.comments_locked
    end

    test "unauth user fails", ~m(guest_conn community blog)a do
      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        }
      }

      assert guest_conn
             |> mutation_error?(
               S.Article.m(:lock_comment, :blog),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end

    test "can undo lock a blog's comment", ~m(community blog user)a do
      {:ok, _} = CMS.Articles.lock_comments(blog.id, user, community: community)
      {:ok, blog} = read_article(community, :blog, article_inner_id(blog, community))
      assert blog.comments_locked

      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        }
      }

      passport_rules = %{
        global: %{is_root: false, permissions: %{}},
        communities: %{community.slug => %{permissions: %{"blog.undo_lock_comment" => true}}},
        community_permissions: %{}
      }

      rule_conn = simu_conn(:user, passport: passport_rules)

      result = rule_conn |> gq_mutation(S.Article.m(:unlock_comment, :blog), variables)

      assert result["innerId"] == to_string(article_inner_id(blog, community))

      {:ok, blog} = read_article(community, :blog, article_inner_id(blog, community))
      assert not blog.comments_locked
    end

    test "unauth user undo fails", ~m(guest_conn community blog)a do
      variables = %{
        command_id: Ecto.UUID.generate(),
        article: %{
          inner_id: article_inner_id(blog, community),
          community: community.slug,
          thread: "BLOG"
        }
      }

      assert guest_conn
             |> mutation_error?(
               S.Article.m(:unlock_comment, :blog),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end
  end

  describe "[article comment pin/unPin]" do
    test "can pin a blog's comment", ~m(owner_conn community blog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, blog, :blog, comment)}
      result = owner_conn |> gq_mutation(S.Comment.m(:pin_comment), variables)

      assert result["innerId"] == to_string(comment.inner_id)
      assert result["isPinned"]
    end

    test "unauth user fails", ~m(guest_conn community blog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      variables = %{comment: comment_path(community, blog, :blog, comment)}

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:pin_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end

    test "can undo pin a blog's comment", ~m(owner_conn community blog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())

      variables = %{comment: comment_path(community, blog, :blog, comment)}
      result = owner_conn |> gq_mutation(S.Comment.m(:undo_pin_comment), variables)

      assert result["innerId"] == to_string(comment.inner_id)
      assert not result["isPinned"]
    end

    test "unauth user undo fails", ~m(guest_conn community blog user)a do
      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :blog,
          article_inner_id(blog, community),
          mock_comment(),
          user,
          Ecto.UUID.generate()
        )

      {:ok, _} = CMS.Comments.pin_comment(comment, user, Ecto.UUID.generate())
      variables = %{comment: comment_path(community, blog, :blog, comment)}

      assert guest_conn
             |> mutation_error?(
               S.Comment.m(:undo_pin_comment),
               variables,
               ErrorCat.code(ProfileErrorCat.account_login())
             )
    end
  end
end
