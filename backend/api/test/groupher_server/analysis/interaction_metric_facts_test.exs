defmodule GroupherServer.Test.Analysis.InteractionMetricFactsTest do
  use GroupherServer.TestMate
  alias GroupherServer.Analysis
  alias Analysis.Model.MetricEvent
  alias CMS.Model.{ArticleUpvote, ArticleUserEmotion}

  for thread <- [:post, :blog, :changelog, :doc] do
    test "#{thread} emits per-emotion totals with the shared article revision and event time" do
      {community, article, _, actor} = mock_article(unquote(thread))
      {:ok, other} = db_insert(:user)
      command = Ecto.UUID.generate()
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
      {:ok, info} = CMS.Artiment.Matcher.match_interaction(article)

      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, command)
      first_id = fact_id(ArticleUserEmotion, article, actor)
      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, command)
      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(article, :beer, other, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, other, Ecto.UUID.generate())

      assert {:ok, _} =
               CMS.Interactions.undo_emotion(article, :heart, actor, Ecto.UUID.generate())

      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())

      assert [first, beer, added, removed, again] = events(article)
      assert Enum.map([first, beer, added, removed, again], & &1.total_after) == [1, 1, 2, 1, 2]

      assert Enum.map([first, beer, added, removed, again], & &1.interaction_revision) ==
               Enum.to_list(first.interaction_revision..(first.interaction_revision + 4))

      assert first.emotion == "heart"
      assert beer.emotion == "beer"
      assert removed.metric == :emotion_removed
      assert removed.fact_id == first_id and first.fact_id == first_id
      assert again.fact_id == fact_id(ArticleUserEmotion, article, actor)
      refute again.fact_id == first_id
      assert first.participant_key == removed.participant_key
      assert first.participant_key == again.participant_key
      assert beer.participant_key == added.participant_key
      refute beer.participant_key == again.participant_key

      assert Repo.one!(
               from(row in info.reaction_info_model,
                 where: row.article_id == ^article.id,
                 select: {row.interaction_revision, row.interaction_snapshot_at}
               )
             ) ==
               {again.interaction_revision, again.occurred_at}

      assert Enum.all?(events(article), &(&1.binding_id == binding.id and &1.value == 1))
    end
  end

  test "re-added votes use a new fact ID and one account shares a per-article key across methods" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    id = fact_id(ArticleUpvote, article, actor)
    assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               :post,
               article,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    assert [added, withdrawn, again, emotion] = events(article)
    assert added.fact_id == withdrawn.fact_id and added.fact_id == id
    assert again.fact_id == fact_id(ArticleUpvote, article, actor)
    refute again.fact_id == id
    assert {:ok, _, _} = Analysis.aggregator_drain()

    submitted =
      Repo.get_by!(Analysis.Model.ArticleParticipationFact, method: :comment, fact_id: comment.id)

    all = [added, withdrawn, again, emotion]
    assert Enum.uniq(Enum.map(all, & &1.user_id)) == [actor.id]
    assert [key] = Enum.uniq(Enum.map(all, & &1.participant_key))
    assert {:ok, ^key} = Ecto.UUID.cast(key)
    assert submitted.participant_key == key
  end

  defp events(article) do
    Repo.all(
      from(e in MetricEvent,
        where: e.article_id == ^article.id and not is_nil(e.total_after),
        order_by: e.interaction_revision
      )
    )
  end

  defp fact_id(schema, article, actor) do
    Repo.one!(
      from(f in schema,
        where: f.article_id == ^article.id and f.user_id == ^actor.id,
        select: f.id
      )
    )
  end
end
