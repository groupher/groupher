defmodule GroupherServer.Test.CMS.Events.Notify.PostTest do
  @moduledoc false

  use GroupherServer.TestMate

  alias GroupherServer.{CMS, Messaging}
  alias GroupherServer.Repo
  alias CMS.Events
  alias CMS.Model.{Article, Comment}

  setup do
    {community, post, _, user} = mock_article(:post)
    {:ok, user2} = db_insert(:user)
    {:ok, user3} = db_insert(:user)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        user,
        Ecto.UUID.generate()
      )

    {:ok, ~m(user2 user3 community post comment)a}
  end

  describe "[upvote notify]" do
    test "shared Comment notification uses the event's explicit request binding",
         ~m(user2 community post comment)a do
      {:ok, destination} = mock_community(user2)
      article = Repo.get!(Article, post.id)

      assert {:ok, {:ok, _}} =
               Repo.transaction(fn ->
                 CMS.Articles.BindingPersist.mirror(article, destination, Ecto.UUID.generate())
               end)

      assert {:ok, {:ok, :done}} =
               Repo.transaction(fn ->
                 CMS.Articles.BindingPersist.unmirror(article, community, Ecto.UUID.generate())
               end)

      retained = %{Repo.get!(Comment, comment.id) | request_community_slug: destination.slug}
      assert {:ok, _} = Events.emit(:notify_upvote, %{target: retained, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          Repo.get!(GroupherServer.Accounts.Model.User, comment.author_id),
          %{},
          %GroupherServer.Pagi.Params.Offset{page: 1, size: 20}
        )

      assert Enum.any?(notifications.entries, &(&1.comment_id == comment.id))
    end

    test "upvote hook should work on post", ~m(user2 community post)a do
      {:ok, post} = CMS.Articles.Store.load_article_for_notification(post.id, community)

      {:ok, article} = CMS.Interactions.upvote(post, user2, Ecto.UUID.generate())
      Events.emit(:notify_upvote, %{target: article, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          post.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 20
          }
        )

      assert notifications.total_count == 1

      notify = notifications.entries |> List.first()
      assert notify.type == :upvote
      assert notify.article_id == post.id
      assert notify.thread == :post
      assert notify.user_id == post.author.user.id
      assert user_exist_in?(user2, notify.from_users)
    end

    test "upvote hook should work on post comment", ~m(user2 post comment)a do
      {:ok, comment} = CMS.Interactions.upvote(comment, user2, Ecto.UUID.generate())
      {:ok, comment_author} = CMS.Comments.Query.Reconcile.load_comment_author(comment.id)
      comment = %{comment | author: comment_author}

      Events.emit(:notify_upvote, %{target: comment, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          comment.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{page: 1, size: 20}
        )

      assert notifications.total_count == 1

      notify = notifications.entries |> List.first()
      assert notify.type == :upvote
      assert notify.article_id == post.id
      assert notify.thread == :post
      assert notify.user_id == comment.author.id
      assert notify.comment_id == comment.id
      assert user_exist_in?(user2, notify.from_users)
    end

    test "undo upvote hook should work on post", ~m(user2 community post)a do
      {:ok, post} = CMS.Articles.Store.load_article_for_notification(post.id, community)

      {:ok, article} = CMS.Interactions.upvote(post, user2, Ecto.UUID.generate())
      Events.emit(:notify_upvote, %{target: article, from_user: user2})

      {:ok, article} = CMS.Interactions.undo_upvote(post, user2, Ecto.UUID.generate())
      Events.emit(:notify_undo_upvote, %{target: article, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          post.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 20
          }
        )

      assert notifications.total_count == 0
    end

    test "undo upvote hook should work on post comment", ~m(user2 comment)a do
      {:ok, comment} = CMS.Interactions.upvote(comment, user2, Ecto.UUID.generate())

      Events.emit(:notify_upvote, %{target: comment, from_user: user2})

      {:ok, comment} = CMS.Interactions.undo_upvote(comment, user2, Ecto.UUID.generate())
      Events.emit(:notify_undo_upvote, %{target: comment, from_user: user2})

      {:ok, comment_author} = CMS.Comments.Query.Reconcile.load_comment_author(comment.id)
      comment = %{comment | author: comment_author}

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          comment.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{page: 1, size: 20}
        )

      assert notifications.total_count == 0
    end
  end

  describe "[collect notify]" do
    test "collect hook should work on post", ~m(user2 community post)a do
      {:ok, post} = CMS.Articles.Store.load_article_for_notification(post.id, community)

      {:ok, _} = CMS.Interactions.collect(post, user2, Ecto.UUID.generate())
      Events.emit(:notify_collect, %{article: post, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          post.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 20
          }
        )

      assert notifications.total_count == 1

      notify = notifications.entries |> List.first()
      assert notify.type == :collect
      assert notify.article_id == post.id
      assert notify.thread == :post
      assert notify.user_id == post.author.user.id
      assert user_exist_in?(user2, notify.from_users)
    end

    test "undo collect hook should work on post", ~m(user2 community post)a do
      {:ok, post} = CMS.Articles.Store.load_article_for_notification(post.id, community)

      {:ok, _} = CMS.Interactions.upvote(post, user2, Ecto.UUID.generate())
      Events.emit(:notify_collect, %{article: post, from_user: user2})

      {:ok, _} = CMS.Interactions.undo_upvote(post, user2, Ecto.UUID.generate())
      Events.emit(:notify_undo_collect, %{article: post, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          post.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 20
          }
        )

      assert notifications.total_count == 0
    end
  end

  describe "[comment notify]" do
    test "post author should get notify after some one comment on it",
         ~m(user2 community post)a do
      {:ok, post} = CMS.Articles.Store.load_article_for_notification(post.id, community)

      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      Events.emit(:notify_comment, %{comment: comment, from_user: user2})

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          post.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 20
          }
        )

      assert notifications.total_count == 1

      notify = notifications.entries |> List.first()
      assert notify.type == :comment
      assert notify.thread == :post
      assert notify.article_id == post.id
      assert notify.user_id == post.author.user.id
      assert user_exist_in?(user2, notify.from_users)
    end

    test "post comment author should get notify after some one reply it",
         ~m(user2 user3 community post)a do
      {:ok, post} = CMS.Articles.Store.load_article_for_notification(post.id, community)

      {:ok, comment} =
        CMS.Comments.create_comment(
          community,
          :post,
          article_inner_id(post, community),
          mock_comment(),
          user2,
          Ecto.UUID.generate()
        )

      {:ok, %{comment: replied_comment}} =
        CMS.Comments.reply_comment_result(
          comment,
          mock_comment(),
          user3,
          Ecto.UUID.generate(),
          community.slug
        )

      Events.emit(:notify_reply, %{reply_comment: replied_comment, from_user: user3})

      comment = Repo.preload(comment, :author)

      {:ok, notifications} =
        Messaging.page_messages(
          :notification,
          comment.author,
          %{},
          %GroupherServer.Pagi.Params.Offset{page: 1, size: 20}
        )

      assert notifications.total_count == 1

      notify = notifications.entries |> List.first()

      assert notify.type == :reply
      assert notify.thread == :post
      assert notify.article_id == post.id
      assert notify.comment_id == replied_comment.id

      assert notify.user_id == comment.author_id
      assert user_exist_in?(user3, notify.from_users)
    end
  end
end
