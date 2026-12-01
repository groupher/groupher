defmodule GroupherServer.Test.Messaging.Mention do
  @moduledoc false

  use GroupherServer.TestMate

  import Ecto.Query, warn: false

  alias GroupherServer.Messaging
  alias Messaging.Model.Mention
  alias CMS.Model.{ArticleLifecycle, ArticlePublic, ArticleReviewBlock}

  setup do
    {community, post, _attrs, _author} = mock_article(:post)
    {:ok, user} = db_insert(:user)
    {:ok, user2} = db_insert(:user)
    {:ok, user3} = db_insert(:user)

    mention_attr = %{
      thread: :post,
      title: post.title,
      article_id: post.id,
      comment_id: nil,
      block_linker: ["tmp"],
      inserted_at: post.updated_at |> DateTime.truncate(:second),
      updated_at: post.updated_at |> DateTime.truncate(:second)
    }

    {:ok, ~m(community post user user2 user3 mention_attr)a}
  end

  describe "mentions" do
    test "transactional record entry rejects calls without a transaction", ~m(post user)a do
      assert {:error, :mention_delivery_requires_transaction} =
               Messaging.record_mention_in_transaction(post, [], user)
    end

    test "does not deliver inbox mentions while Gate hides review-restricted content",
         ~m(post user user2 mention_attr)a do
      _lifecycle = Repo.get_by!(ArticleLifecycle, article_id: post.id)

      Repo.insert!(%ArticleReviewBlock{
        article_id: post.id,
        type: :human_review_hold,
        source_ref: "mention-test",
        source: :request,
        applied_at: DateTime.utc_now(:second)
      })

      mentions = [Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user2.id})]

      assert {:error, :content_not_public} = Messaging.send_mention(post, mentions, user)

      assert Repo.aggregate(from(m in Mention, where: m.article_id == ^post.id), :count) == 0
    end

    test "can get unread mention count of a user", ~m(post user user2 user3 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user3.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user2.id, to_user_id: user3.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user2)
      {:ok, count} = Messaging.unread_count(:mention, user3.id)

      assert count == 1
    end

    test "can batch send mentions", ~m(post user user2 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user2.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      snapshot_id = Repo.get!(ArticlePublic, post.id).snapshot_id

      assert Repo.get_by!(Mention, article_id: post.id, to_user_id: user2.id).content_token ==
               "article-snapshot:#{snapshot_id}"

      {:ok, result} =
        Messaging.page_messages(:mention, user2, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      mention = result.entries |> List.first()

      assert mention.title == post.title
      assert mention.article_id == post.id
      assert mention.user.login == user.login
    end

    test "replaying a mention preserves its read state and does not duplicate it",
         ~m(post user user2 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user2.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      {:ok, unread} =
        Messaging.page_messages(:mention, user2, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      [mention] = unread.entries
      {:ok, _} = Messaging.mark_messages_read(:mention, [mention.id], user2)

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      {:ok, result} =
        Messaging.page_messages(
          :mention,
          user2,
          %{read: true},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 10
          }
        )

      assert result.total_count == 1
      assert hd(result.entries).read
    end

    test "adding a recipient preserves existing mention history",
         ~m(post user user2 user3 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user2.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      {:ok, result} =
        Messaging.page_messages(:mention, user2, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      assert result.total_count == 1

      {:ok, result} =
        Messaging.page_messages(:mention, user3, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      assert result.total_count == 0

      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user3.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      {:ok, result} =
        Messaging.page_messages(:mention, user2, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      assert result.total_count == 1

      {:ok, result} =
        Messaging.page_messages(:mention, user3, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      assert result.total_count == 1
    end

    test "legacy revision fields cannot change the current Snapshot delivery identity",
         ~m(post user user2 mention_attr)a do
      mentions = [Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user2.id})]

      assert {:ok, :pass} = Messaging.send_mention(post, mentions, user)
      stale = Map.put(post, :revision_id, Ecto.UUID.generate())
      assert {:ok, :pass} = Messaging.send_mention(stale, mentions, user)

      assert Repo.aggregate(
               from(mention in Mention,
                 where: mention.article_id == ^post.id and mention.to_user_id == ^user2.id
               ),
               :count
             ) == 1
    end
  end

  describe "mark read" do
    test "can mark read a mention", ~m(post user user2 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user.id, to_user_id: user2.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user)

      {:ok, result} =
        Messaging.page_messages(:mention, user2, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      mention = result.entries |> List.first()
      {:ok, _} = Messaging.mark_messages_read(:mention, [mention.id], user2)

      {:ok, result} =
        Messaging.page_messages(
          :mention,
          user2,
          %{read: true},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 10
          }
        )

      mention = result.entries |> List.first()

      assert mention.read
    end

    test "can mark multi mention as read", ~m(community post user user2 user3 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user2.id, to_user_id: user.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user2)

      {_community, post2, _attrs, _author} = mock_article(:post, community, user3)
      mention_attr2 = Map.merge(mention_attr, %{article_id: post2.id, title: post2.title})

      mention_contents = [
        Map.merge(mention_attr2, %{from_user_id: user3.id, to_user_id: user.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post2, mention_contents, user3)

      {:ok, result} =
        Messaging.page_messages(:mention, user, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      mention1 = result.entries |> List.first()
      mention2 = result.entries |> List.last()

      {:ok, _} = Messaging.mark_messages_read(:mention, [mention1.id, mention2.id], user)

      {:ok, result} =
        Messaging.page_messages(
          :mention,
          user,
          %{read: true},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 10
          }
        )

      mention1 = result.entries |> List.first()
      mention2 = result.entries |> List.last()

      assert mention1.read
      assert mention2.read
    end

    test "can mark read all", ~m(community post user user2 user3 mention_attr)a do
      mention_contents = [
        Map.merge(mention_attr, %{from_user_id: user2.id, to_user_id: user.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post, mention_contents, user2)

      {_community, post2, _attrs, _author} = mock_article(:post, community, user3)
      mention_attr2 = Map.merge(mention_attr, %{article_id: post2.id, title: post2.title})

      mention_contents = [
        Map.merge(mention_attr2, %{from_user_id: user3.id, to_user_id: user.id})
      ]

      {:ok, :pass} = Messaging.send_mention(post2, mention_contents, user3)

      {:ok, result} =
        Messaging.page_messages(:mention, user, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      assert result.total_count == 2

      {:ok, _} = Messaging.mark_all_messages_read(:mention, user)

      {:ok, result} =
        Messaging.page_messages(:mention, user, %{}, %GroupherServer.Pagi.Params.Offset{
          page: 1,
          size: 10
        })

      assert result.total_count == 0

      {:ok, result} =
        Messaging.page_messages(
          :mention,
          user,
          %{read: true},
          %GroupherServer.Pagi.Params.Offset{
            page: 1,
            size: 10
          }
        )

      assert result.total_count == 2
    end
  end
end
