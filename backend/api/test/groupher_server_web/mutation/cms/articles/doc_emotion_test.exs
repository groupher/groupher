defmodule GroupherServer.Test.Mutation.Articles.DocEmotion do
  @moduledoc false

  use GroupherServer.TestMate

  defp emotion_entry(emotions, type) do
    Enum.find(emotions || [], &(&1["type"] == String.upcase(to_string(type))))
  end

  setup do
    {community, doc, _, user} = mock_article(:doc)

    guest_conn = simu_conn(:guest)
    user_conn = simu_conn(:user)
    owner_conn = simu_conn(:user, user)

    {:ok, ~m(user_conn user guest_conn owner_conn community doc)a}
  end

  describe "[doc emotion]" do
    test "login user can emotion to a doc", ~m(community doc user_conn)a do
      variables = %{
        article: %{
          inner_id: article_inner_id(doc, community),
          community: community.slug,
          thread: "DOC"
        },
        emotion: "BEER"
      }

      article = user_conn |> gq_mutation(S.Article.m(:emotion_article, :doc), variables)

      assert is_nil(emotion_entry(article["articleStats"]["emotionCounts"], :beer))
      assert get_in(article, ["interactionState", "viewerEmotion"]) == "BEER"
      GroupherServer.Test.PostUpvoteFixture.project!(doc)

      assert %{count: 1} =
               Enum.find(CMS.Interactions.public_state(doc).emotions, &(&1.emotion == :beer))
    end

    test "login user can undo emotion to a doc", ~m(community doc user owner_conn)a do
      {:ok, _} = CMS.Interactions.emotion(doc, :beer, user, Ecto.UUID.generate())

      variables = %{
        article: %{
          inner_id: article_inner_id(doc, community),
          community: community.slug,
          thread: "DOC"
        },
        emotion: "BEER"
      }

      article = owner_conn |> gq_mutation(S.Article.m(:undo_emotion_article, :doc), variables)

      assert is_nil(emotion_entry(article["articleStats"]["emotionCounts"], :beer))
    end
  end
end
