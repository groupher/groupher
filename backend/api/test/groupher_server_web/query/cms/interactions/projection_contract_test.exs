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
