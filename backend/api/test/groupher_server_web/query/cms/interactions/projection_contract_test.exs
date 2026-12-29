defmodule GroupherServer.Test.Query.CMS.Interactions.ProjectionContractTest do
  @moduledoc "Verifies the public GraphQL Interaction projection contract."

  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS
  alias GroupherServerWeb.Schema

  @operation """
  query ProjectionContract(
    $paths: [ArticlePathInput!]!
    $article: ArticlePathInput!
    $commentInnerIds: [ID!]!
  ) {
    articleViewerStates(paths: $paths) {
      community
      thread
      innerId
      viewerHasViewed
    }
    articleInteractionStates(paths: $paths) {
      community
      thread
      innerId
      interactionRevision
      viewerHasUpvoted
      viewerHasCollected
      viewerEmotion
    }
    commentViewerStates(article: $article, commentInnerIds: $commentInnerIds) {
      innerId
      viewerHasUpvoted
      emotions {
        type
        viewerHasReacted
      }
    }
    commentReconcileStates(article: $article, commentInnerIds: $commentInnerIds) {
      article {
        innerId
        commentsRevision
      }
      entries {
        commentInnerId
        comment {
          innerId
          commentInteractionRevision
          viewerHasUpvoted
          emotions {
            type
            count
            viewerHasReacted
          }
        }
      }
    }
  }
  """

  @comments """
  query CommentStates($article: ArticlePathInput!, $ids: [ID!]!) {
    commentViewerStates(article: $article, commentInnerIds: $ids) {
      innerId
      viewerHasUpvoted
    }
    commentReconcileStates(article: $article, commentInnerIds: $ids) {
      entries { commentInnerId comment { innerId } }
    }
  }
  """

  test "评论状态按首次请求顺序去重，完整对账保留缺失项和重复项" do
    {site, post, _attrs, author} = mock_article(:post)
    {:ok, viewer} = db_insert(:user)

    [first, second, third] =
      for _ <- 1..3 do
        {:ok, comment} =
          CMS.Comments.create_comment(
            site,
            :post,
            article_inner_id(post, site),
            mock_comment(),
            author,
            Ecto.UUID.generate()
          )

        comment
      end

    assert {:ok, _} = CMS.Interactions.upvote(second, viewer, Ecto.UUID.generate())
    [a, b, c] = Enum.map([first, second, third], &to_string(&1.inner_id))
    ids = [c, "999999", b, c, a]
    args = %{article: article_path(site, post, :post), ids: ids}

    assert %{"data" => response} =
             simu_conn(:user, viewer)
             |> post("/graphql", query: @comments, variables: args)
             |> json_response(200)

    assert response["commentViewerStates"] == [
             %{"innerId" => c, "viewerHasUpvoted" => false},
             %{"innerId" => b, "viewerHasUpvoted" => true},
             %{"innerId" => a, "viewerHasUpvoted" => false}
           ]

    assert response["commentReconcileStates"]["entries"] == [
             %{"commentInnerId" => c, "comment" => %{"innerId" => c}},
             %{"commentInnerId" => "999999", "comment" => nil},
             %{"commentInnerId" => b, "comment" => %{"innerId" => b}},
             %{"commentInnerId" => c, "comment" => %{"innerId" => c}},
             %{"commentInnerId" => a, "comment" => %{"innerId" => a}}
           ]
  end

  test "私有 Post 评论状态和对账只允许现役成员读取" do
    {:ok, owner} = db_insert(:user)
    {:ok, member} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    params = %{action: :private, user_id: 0, member_id: 0, boundary: 0}
    assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), params)
    grant = %{params | action: :grant, user_id: member.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member_id}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    attrs =
      mock_attrs(:post, %{community_id: site.id, author: %{user: owner}})
      |> Map.delete(:body)
      |> Map.put(:body_bag, mock_body_bag(mock_rich_text("private")))

    assert {:ok, %{article: post}} =
             CMS.Articles.create_and_publish_article(site, :post, attrs, owner,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               site,
               :post,
               article_inner_id(post, site),
               mock_comment(),
               owner,
               Ecto.UUID.generate()
             )

    id = to_string(comment.inner_id)
    args = %{article: article_path(site, post, :post), ids: [id]}
    conn = simu_conn(:user, member)

    assert %{"data" => result} =
             conn |> post("/graphql", query: @comments, variables: args) |> json_response(200)

    assert [%{"innerId" => ^id}] = result["commentViewerStates"]
    assert [%{"comment" => %{"innerId" => ^id}}] = result["commentReconcileStates"]["entries"]

    revoke = %{grant | action: :revoke, member_id: member_id, boundary: 2}
    assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoke)
    assert query_error?(conn, @comments, args)
    assert {:error, _} = CMS.comment_viewer_states(args.article, [id], member)
    assert {:error, _} = CMS.reconcile_comment_states(args.article, [id], member)
  end

  test "authenticated batch read exposes the complete selected response shape" do
    {community, post, _attrs, user} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        user,
        Ecto.UUID.generate()
      )

    assert {:ok, _} = CMS.Interactions.upvote(post, user, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(post, :beer, user, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(comment, user, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(comment, :downvote, user, Ecto.UUID.generate())

    article = %{
      "community" => community.slug,
      "thread" => "POST",
      "innerId" => Integer.to_string(article_inner_id(post, community))
    }

    variables = %{
      "paths" => [article],
      "article" => article,
      "commentInnerIds" => [Integer.to_string(comment.inner_id), "999999"]
    }

    assert {:ok, %{data: response}} =
             Absinthe.run(@operation, Schema,
               variables: variables,
               context: %{cur_user: user}
             )

    article_inner_id = Integer.to_string(article_inner_id(post, community))
    comment_inner_id = Integer.to_string(comment.inner_id)

    private_emotions =
      Enum.map(CMS.Interactions.Config.comment_emotions(), fn emotion ->
        %{
          "type" => emotion |> Atom.to_string() |> String.upcase(),
          "viewerHasReacted" => emotion == :downvote
        }
      end)

    expected = %{
      "articleViewerStates" => [
        %{
          "community" => community.slug,
          "thread" => "POST",
          "innerId" => article_inner_id,
          "viewerHasViewed" => false
        }
      ],
      "articleInteractionStates" => [
        %{
          "community" => community.slug,
          "thread" => "POST",
          "innerId" => article_inner_id,
          "interactionRevision" => 0,
          "viewerHasUpvoted" => true,
          "viewerHasCollected" => false,
          "viewerEmotion" => "BEER"
        }
      ],
      "commentViewerStates" => [
        %{
          "innerId" => comment_inner_id,
          "viewerHasUpvoted" => true,
          "emotions" => private_emotions
        }
      ],
      "commentReconcileStates" => %{
        "article" => %{
          "innerId" => article_inner_id(post, community),
          "commentsRevision" => 2
        },
        "entries" => [
          %{
            "commentInnerId" => comment_inner_id,
            "comment" => %{
              "innerId" => comment_inner_id,
              "commentInteractionRevision" => 0,
              "viewerHasUpvoted" => true,
              "emotions" => [
                %{
                  "type" => "DOWNVOTE",
                  "count" => 0,
                  "viewerHasReacted" => true
                }
              ]
            }
          },
          %{"commentInnerId" => "999999", "comment" => nil}
        ]
      }
    }

    assert response == expected
    GroupherServer.Test.PostUpvoteFixture.project!(post)

    assert {:ok, %{data: published}} =
             Absinthe.run(@operation, Schema, variables: variables, context: %{cur_user: user})

    assert get_in(published, ["articleInteractionStates", Access.at(0), "interactionRevision"]) ==
             1

    assert get_in(published, [
             "commentReconcileStates",
             "entries",
             Access.at(0),
             "comment",
             "commentInteractionRevision"
           ]) == 2

    assert get_in(published, [
             "commentReconcileStates",
             "entries",
             Access.at(0),
             "comment",
             "emotions",
             Access.at(0),
             "count"
           ]) == 1
  end

  test "anonymous private-state fields stay empty while reconciliation remains readable" do
    {community, post, _attrs, user} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        user,
        Ecto.UUID.generate()
      )

    article = %{
      "community" => community.slug,
      "thread" => "POST",
      "innerId" => Integer.to_string(article_inner_id(post, community))
    }

    variables = %{
      "paths" => [article],
      "article" => article,
      "commentInnerIds" => [Integer.to_string(comment.inner_id)]
    }

    assert {:ok, %{data: response}} =
             Absinthe.run(@operation, Schema, variables: variables, context: %{cur_user: nil})

    assert response["articleViewerStates"] == []
    assert response["articleInteractionStates"] == []
    assert response["commentViewerStates"] == []

    assert response["commentReconcileStates"]["entries"] == [
             %{
               "commentInnerId" => Integer.to_string(comment.inner_id),
               "comment" => %{
                 "innerId" => Integer.to_string(comment.inner_id),
                 "commentInteractionRevision" => 0,
                 "viewerHasUpvoted" => false,
                 "emotions" => []
               }
             }
           ]
  end
end
