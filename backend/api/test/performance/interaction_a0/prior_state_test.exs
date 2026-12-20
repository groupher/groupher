Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)

defmodule InteractionA0.PriorStateTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Analysis.Model.ArticleParticipant
  alias CMS.Model.{ArticleBinding, ArticleUpvote, PostReactionInfo}
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.Performance.SqlCapture
  @endpoint InteractionA0.Endpoint
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  test "prior identity mapping preserves foreground state and critical SQL footprint" do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, owner} = user()
      {:ok, community} = mock_community(owner)
      {_, old, _, _} = mock_article(:post, community, owner)
      {_, prepared, _, _} = mock_article(:post, community, owner)

      old_actors =
        for _ <- 1..2 do
          {:ok, actor} = user()
          {:ok, _} = CMS.Interactions.upvote(old, actor, Ecto.UUID.generate())
          {:ok, _} = CMS.Interactions.undo_upvote(old, actor, Ecto.UUID.generate())
          actor
        end

      {:ok, initializer} = user()
      {:ok, template} = InteractionA0.PriorState.template(prepared, initializer)

      actors =
        for _ <- 1..2 do
          {:ok, actor} = user()
          assert {:ok, 1} = InteractionA0.PriorState.seed_member(prepared, actor, template)
          actor
        end

      for {article, members} <- [{old, old_actors}, {prepared, actors}] do
        assert Repo.aggregate(
                 from(f in ArticleUpvote, where: f.article_id == ^article.id),
                 :count
               ) == 0

        assert Repo.one!(
                 from(s in PostReactionInfo,
                   where: s.article_id == ^article.id,
                   select: s.upvotes_count
                 )
               ) == 0

        for actor <- members do
          p = Repo.get_by!(ArticleParticipant, article_id: article.id, user_id: actor.id)
          assert p.counted == template.counted and p.detached_at == template.detached_at
          assert is_binary(p.id) and is_binary(p.listing_ref)
        end
      end

      results =
        for {article, actor} <- [{old, hd(old_actors)}, {prepared, hd(actors)}] do
          before =
            Repo.one!(
              from(s in PostReactionInfo,
                where: s.article_id == ^article.id,
                select: s.interaction_revision
              )
            )

          binding =
            Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

          id = Ecto.UUID.generate()

          doc =
            File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), "UpvotePost.graphql"))

          {{:ok, body}, sample} =
            SqlCapture.capture(id, "UpvotePost", fn ->
              response =
                simu_conn(:user, actor)
                |> put_private(:a0_group, :g0)
                |> put_req_header("x-request-id", id)
                |> post("/graphql", %{
                  query: doc,
                  operationName: "UpvotePost",
                  variables: %{
                    article: %{
                      community: community.slug,
                      thread: "POST",
                      innerId: to_string(binding.inner_id)
                    },
                    commandId: Ecto.UUID.generate()
                  }
                })
                |> json_response(200)

              {:ok, response}
            end)

          assert body["errors"] in [nil, []]
          result = body["data"]["upvotePost"]
          assert result["reactionOutcome"] == "CHANGED"
          assert result["articleStats"]["upvotesCount"] == 1
          assert result["interactionState"]["viewerHasUpvoted"] == true
          assert result["articleStats"]["interactionRevision"] == before + 1

          critical =
            sample.queries
            |> Enum.filter(
              &(&1.source in [
                  "article_upvotes",
                  "post_reaction_infos",
                  "command_receipts",
                  "analysis_metric_events",
                  "outbox_events",
                  "article_participants"
                ])
            )
            |> Enum.frequencies_by(&{&1.source, &1.verb})

          assert Enum.any?(Map.keys(critical), fn {source, _} -> source == "article_upvotes" end)
          assert Enum.any?(Map.keys(critical), fn {source, _} -> source == "command_receipts" end)

          %{
            critical: critical,
            private:
              Map.drop(result["interactionState"], ["community", "innerId", "interactionRevision"]),
            public:
              Map.drop(result["articleStats"], [
                "community",
                "innerId",
                "snapshotAt",
                "interactionRevision"
              ])
          }
        end

      assert hd(results) == List.last(results)
      assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(community.slug)
    end)
  end

  defp user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "p" <> String.slice(key, 0, 17), email: key <> "@example.test"})
    )
  end
end
