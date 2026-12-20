defmodule GroupherServer.Test.Analysis.InteractionMetricFactsTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Analysis
  alias Analysis.Model.{InteractionAction, InteractionHour, MetricEvent}
  alias CMS.Interactions.Consumers.Analysis, as: Consumer
  alias CMS.Interactions.Model.InteractionEvent
  alias CMS.Model.{ArticleUpvote, ArticleUserEmotion}
  alias CMS.Outbox.InteractionDispatcher

  for thread <- [:post, :blog, :changelog, :doc] do
    test "#{thread} records exact emotion actions, fact identities and per-emotion hour deltas" do
      {community, article, _, actor} = mock_article(unquote(thread))
      {:ok, other} = db_insert(:user)
      command = Ecto.UUID.generate()
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, command)
      first_id = fact_id(ArticleUserEmotion, article, actor)
      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, command)
      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(article, :beer, other, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, other, Ecto.UUID.generate())

      assert {:ok, _} =
               CMS.Interactions.undo_emotion(article, :heart, actor, Ecto.UUID.generate())

      assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())
      again_id = fact_id(ArticleUserEmotion, article, actor)
      refute again_id == first_id

      sources = events(article)
      assert length(sources) == 5
      first = Enum.find(sources, &(&1.action == :add and fact_identity?(&1, first_id)))
      removed = Enum.find(sources, &(&1.action == :remove and fact_identity?(&1, first_id)))
      again = Enum.find(sources, &(&1.action == :add and fact_identity?(&1, again_id)))
      beer = Enum.find(sources, &(&1.emotion == "beer"))
      added = Enum.find(sources, &(&1.emotion == "heart" and &1.identity_ref == other.id))

      assert %InteractionEvent{} = first
      assert %InteractionEvent{} = removed
      assert %InteractionEvent{} = again
      assert %InteractionEvent{} = beer
      assert %InteractionEvent{} = added

      assert Enum.all?(
               sources,
               &(&1.binding_ref == binding.id and &1.community_ref == community.id)
             )

      assert Enum.all?(sources, &match?(%DateTime{}, &1.occurred_at))

      refute Repo.exists?(
               from(e in MetricEvent,
                 where: e.article_id == ^article.id and not is_nil(e.total_after)
               )
             )

      assert {:ok, count} = InteractionDispatcher.dispatch()
      assert count >= 5
      assert {:ok, _} = Consumer.run()

      actions =
        Repo.all(from(a in InteractionAction, where: a.article_id == ^article.id))
        |> Map.new(&{&1.event_id, &1})

      assert map_size(actions) == 5
      assert actions[first.id].participant_key == actions[removed.id].participant_key
      assert actions[first.id].participant_key == actions[again.id].participant_key
      assert actions[beer.id].participant_key == actions[added.id].participant_key
      refute actions[beer.id].participant_key == actions[again.id].participant_key

      assert [{"beer", 1, 0, 1}, {"heart", 3, 1, 2}] ==
               Repo.all(
                 from(h in InteractionHour,
                   where: h.article_id == ^article.id and h.type == "emotion",
                   group_by: h.emotion,
                   order_by: h.emotion,
                   select:
                     {h.emotion, type(sum(h.adds), :integer), type(sum(h.removes), :integer),
                      type(sum(h.net), :integer)}
                 )
               )
    end
  end

  test "re-added votes have a new fact identity and one account shares a participant key across methods" do
    {_, article, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    id = fact_id(ArticleUpvote, article, actor)
    assert {:ok, _} = CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    again_id = fact_id(ArticleUpvote, article, actor)
    refute again_id == id
    assert {:ok, _} = CMS.Interactions.emotion(article, :heart, actor, Ecto.UUID.generate())

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               :post,
               article,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    sources = events(article)
    assert length(sources) == 4
    assert Enum.uniq(Enum.map(sources, & &1.identity_ref)) == [actor.id]
    assert Enum.count(sources, &(&1.type == :upvote and fact_identity?(&1, id))) == 2
    assert Enum.count(sources, &(&1.type == :upvote and fact_identity?(&1, again_id))) == 1

    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = Consumer.run()
    assert {:ok, _, _} = Analysis.aggregator_drain()

    actions = Repo.all(from(a in InteractionAction, where: a.article_id == ^article.id))
    assert length(actions) == 4
    assert [key] = Enum.uniq(Enum.map(actions, & &1.participant_key))
    assert {:ok, ^key} = Ecto.UUID.cast(key)

    submitted =
      Repo.get_by!(Analysis.Model.ArticleParticipationFact, method: :comment, fact_id: comment.id)

    assert submitted.participant_key == key
  end

  defp events(article) do
    Repo.all(from(e in InteractionEvent, where: e.article_ref == ^article.id))
  end

  defp fact_identity?(event, id), do: String.ends_with?(event.fact_ref, "/#{id}")

  defp fact_id(schema, article, actor) do
    Repo.one!(
      from(f in schema,
        where: f.article_id == ^article.id and f.user_id == ^actor.id,
        select: f.id
      )
    )
  end
end
