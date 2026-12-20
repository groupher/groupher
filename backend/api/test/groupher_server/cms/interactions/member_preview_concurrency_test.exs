defmodule GroupherServer.Test.CMS.Interactions.MemberPreviewConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.{Consumers, Events, MemberPreviews, Projection.AsyncStats}
  alias CMS.Interactions.Model.{MemberPreview, ReactionStats}
  alias CMS.Model.{ArticleUpvote, ArticleUserEmotion}
  alias CMS.Outbox.InteractionDispatcher

  test "a fact inserted before five other commits cannot displace newer members when delivered last" do
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!()

    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, author} = mock_article(:post)
      [first | rest] = for _ <- 1..6, do: elem(db_insert(:user), 1)
      owner = self()

      try do
        first_write =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.transact_result(fn ->
                facts = insert_facts(article, first, author)
                send(owner, :first_fact_inserted)

                receive do
                  :project -> record(article, first, facts)
                after
                  15_000 -> {:error, :barrier_timeout}
                end
              end)
            end)
          end)

        assert_receive :first_fact_inserted, 5_000

        for actor <- rest do
          assert {:ok, _} =
                   Repo.transact_result(fn ->
                     record(article, actor, insert_facts(article, actor, author))
                   end)
        end

        refresh()
        send(first_write.pid, :project)
        assert {:ok, _} = Task.await(first_write, 15_000)
        refresh()

        for {schema, type, emotion} <- [
              {ArticleUpvote, "upvote", "fixed"},
              {ArticleUserEmotion, "emotion", "beer"}
            ] do
          expected =
            Repo.all(
              from(f in schema,
                where: f.article_id == ^article.id,
                order_by: [desc: f.inserted_at, desc: f.id],
                limit: 5,
                select: f.user_id
              )
            )

          preview =
            Repo.get_by!(MemberPreview, article_id: article.id, type: type, emotion: emotion)

          count =
            Repo.one!(
              from(s in ReactionStats,
                where: s.article_id == ^article.id and s.type == ^type and s.emotion == ^emotion,
                select: s.count
              )
            )

          assert count == 6
          assert preview.revision == 1
          assert length(expected) == 5
          refute first.id in expected
          assert preview.members == expected
        end

        for role <- [:analysis, :ticket, :achievement, :notification, :search, :cache],
            do: assert({:ok, _} = Consumers.run(role))
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp insert_facts(article, actor, author) do
    upvote =
      Repo.insert!(%ArticleUpvote{article_id: article.id, thread: :post, user_id: actor.id})

    emotion =
      Repo.insert!(%ArticleUserEmotion{
        article_id: article.id,
        emotion: "beer",
        user_id: actor.id,
        received_user_id: author.id
      })

    {upvote.id, emotion.id}
  end

  defp record(article, actor, {upvote, emotion}) do
    with {:ok, :changed} <-
           Events.record_change(
             article,
             actor,
             :upvote,
             "fixed",
             :add,
             upvote,
             Ecto.UUID.generate()
           ) do
      Events.record_change(article, actor, :emotion, "beer", :add, emotion, Ecto.UUID.generate())
    end
  end

  defp refresh do
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, _} = AsyncStats.run()
    assert {:ok, _} = MemberPreviews.run()
  end
end
