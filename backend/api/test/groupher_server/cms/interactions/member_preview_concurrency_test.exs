defmodule GroupherServer.Test.CMS.Interactions.MemberPreviewConcurrencyTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.{Model.MemberPreviewBatch, Projection}
  alias CMS.Model.{ArticleUpvote, ArticleUserEmotion, PostEmotionInfo, PostReactionInfo}

  test "a fact inserted before five other commits cannot displace a newer member when it projects last" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, author} = mock_article(:post)

      users =
        for _ <- 1..6 do
          {:ok, user} = db_insert(:user)
          user
        end

      [first | rest] = users
      owner = self()

      try do
        # Exercise the projection protocol independently of Gate's current locks.
        # The old transaction holds only its inserted fact rows when the five commit.
        first_write =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.transact(fn ->
                insert_facts(article, first, author)
                send(owner, :first_fact_inserted)

                receive do
                  :project -> project(article, first)
                after
                  15_000 -> {:error, :barrier_timeout}
                end
              end)
            end)
          end)

        assert_receive :first_fact_inserted, 5_000

        for actor <- rest do
          assert {:ok, _} =
                   Repo.transact(fn ->
                     insert_facts(article, actor, author)
                     project(article, actor)
                   end)
        end

        old_jobs = refresh_batches(article)
        send(first_write.pid, :project)
        assert {:ok, _} = Task.await(first_write, 15_000)
        new_jobs = refresh_batches(article)
        assert MapSet.disjoint?(MapSet.new(old_jobs), MapSet.new(new_jobs))

        for id <- old_jobs, do: assert({:ok, :pass} = CMS.refresh_member_preview(id))

        for {schema, selector} <- [{ArticleUpvote, :upvote}, {ArticleUserEmotion, :emotion}] do
          expected =
            Repo.all(
              from(f in schema,
                where: f.article_id == ^article.id,
                order_by: [desc: f.inserted_at, desc: f.id],
                limit: 5,
                select: f.user_id
              )
            )

          {members, count, revision} =
            case selector do
              :upvote ->
                Repo.one!(
                  from(p in PostReactionInfo,
                    where: p.article_id == ^article.id,
                    select: {p.latest_upvoted_users, p.upvotes_count, p.upvote_preview_revision}
                  )
                )

              :emotion ->
                Repo.one!(
                  from(p in PostEmotionInfo,
                    where: p.article_id == ^article.id and p.emotion == "beer",
                    select: {p.latest_users, p.users_count, p.preview_revision}
                  )
                )
            end

          assert count == 6
          assert revision == 1
          assert length(expected) == 5
          refute first.id in expected
          assert Enum.map(members, & &1["id"]) == expected
        end
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp insert_facts(article, actor, author) do
    Repo.insert!(%ArticleUpvote{article_id: article.id, thread: :post, user_id: actor.id})

    Repo.insert!(%ArticleUserEmotion{
      article_id: article.id,
      emotion: "beer",
      user_id: actor.id,
      received_user_id: author.id
    })
  end

  defp project(article, actor) do
    with {:ok, _} <- Projection.add_upvote(article, actor) do
      Projection.add_emotion(article, :beer, actor)
    end
  end

  defp refresh_batches(article) do
    query = from(b in MemberPreviewBatch, where: b.article_id == ^article.id)
    assert {2, _} = Repo.update_all(query, set: [available_at: DateTime.utc_now()])

    for b <- Repo.all(query) do
      assert {:ok, :pass} = CMS.refresh_member_preview(b.batch_id)
      b.batch_id
    end
  end
end
