defmodule GroupherServer.Test.CMS.Interactions.AsyncRuntimeTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Phoenix.ConnTest
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}

  alias CMS.Interactions.Model.{
    ConsumerProgress,
    ConsumerTodo,
    InteractionEvent,
    MemberPreview,
    ReactionStats
  }

  alias CMS.Model.ArticleBinding
  alias CMS.Outbox.InteractionDispatcher

  @endpoint GroupherServerWeb.Endpoint
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 30_000

  @upvote """
  mutation UpvotePost($article: ArticlePathInput!, $commandId: ID!) {
    upvotePost(article: $article, commandId: $commandId) {
      commandId reactionOutcome previewRequested
      articleStats { upvotesCount interactionRevision }
      interactionState { viewerHasUpvoted interactionRevision publishedUpvotesCount publishedViewerHasUpvoted }
    }
  }
  """

  @private_state """
  query PrivateState($paths: [ArticlePathInput!]!) {
    articleInteractionStates(paths: $paths) {
      interactionRevision viewerHasUpvoted publishedUpvotesCount publishedViewerHasUpvoted
    }
  }
  """

  @preview """
  query Preview($article: ArticlePathInput!) {
    reactionMemberPreview(article: $article, type: UPVOTE) {
      latestUsers { login }
      previewRevision previewPending
    }
  }
  """

  setup do
    :ok = GroupherServer.Test.InteractionCacheFixture.configure!()
    :ok
  end

  test "真实 Plug GraphQL 提交后，由监督树和 Oban 自动发布并独立读回" do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert String.ends_with?(target[:database], "_test")
    assert Repo.config()[:database] == target[:database]

    start_supervised!(
      Supervisor.child_spec(
        {Repo,
         name: GroupherServer.InteractionRepo,
         pool: DBConnection.ConnectionPool,
         pool_size: 2,
         telemetry_prefix: [:groupher_server, :interaction_repo]},
        id: GroupherServer.InteractionRepo
      )
    )

    start_supervised!(
      {Oban,
       repo: Repo,
       get_dynamic_repo: fn -> GroupherServer.InteractionRepo end,
       queues: [
         interaction_dispatch: 1,
         interaction_stats: 2,
         interaction_preview: 1,
         interaction_effects: 2
       ],
       plugins: [],
       testing: :disabled,
       log: false}
    )

    Sandbox.unboxed_run(Repo, fn ->
      {community, article, _, actor} = mock_article(:post)
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
      path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
      variables = %{article: path, commandId: Ecto.UUID.generate()}

      response =
        post(simu_conn(:user, actor), "/graphql", %{query: @upvote, variables: variables})
        |> json_response(200)

      assert %{
               "data" => %{
                 "upvotePost" => %{
                   "reactionOutcome" => "CHANGED",
                   "previewRequested" => true,
                   "articleStats" => %{"upvotesCount" => 0},
                   "interactionState" => %{
                     "viewerHasUpvoted" => true,
                     "publishedUpvotesCount" => 0,
                     "publishedViewerHasUpvoted" => false
                   }
                 }
               }
             } = response

      assert %{wakeup_pending: true} =
               Repo.get_by!(InteractionEvent, stable_target_ref: article.id)

      start_supervised!(InteractionDispatcher)

      await(
        fn ->
          Repo.exists?(
            from(s in ReactionStats, where: s.article_id == ^article.id and s.count == 1)
          ) and
            Repo.exists?(
              from(p in ConsumerProgress,
                where:
                  p.consumer == "preview" and p.target_ref == ^article.id and
                    p.requested == p.applied
              )
            ) and
            not Repo.exists?(
              from(t in ConsumerTodo,
                where: t.target_ref == ^article.id and t.status not in [:done, :terminated]
              )
            ) and
            Repo.aggregate(
              from(p in ConsumerProgress,
                where:
                  p.target_ref == ^article.id and p.consumer in ["search", "cache"] and
                    p.requested == p.applied
              ),
              :count
            ) == 3
        end,
        System.monotonic_time(:millisecond) + 10_000
      )

      assert %{wakeup_pending: false} =
               Repo.get_by!(InteractionEvent, stable_target_ref: article.id)

      assert %{status: :done} =
               Repo.get_by!(ConsumerTodo, consumer: "stats", target_ref: article.id)

      assert %{members: [actor_id], revision: 1} =
               Repo.get_by!(MemberPreview, article_id: article.id)

      assert actor_id == actor.id

      preview =
        post(simu_conn(:guest), "/graphql", %{query: @preview, variables: %{article: path}})
        |> json_response(200)

      assert %{
               "data" => %{
                 "reactionMemberPreview" => %{
                   "latestUsers" => [%{"login" => login}],
                   "previewPending" => false,
                   "previewRevision" => 1
                 }
               }
             } = preview

      assert login == actor.login

      private_conn =
        post(simu_conn(:user, actor), "/graphql", %{
          query: @private_state,
          variables: %{paths: [path]}
        })

      assert Plug.Conn.get_resp_header(private_conn, "cache-control") == ["no-store"]

      assert %{
               "data" => %{
                 "articleInteractionStates" => [
                   %{
                     "interactionRevision" => 1,
                     "viewerHasUpvoted" => true,
                     "publishedUpvotesCount" => 1,
                     "publishedViewerHasUpvoted" => true
                   }
                 ]
               }
             } = json_response(private_conn, 200)

      assert {:ok, stats} = CMS.ArticleStats.for_article(article, community)
      assert stats.upvotes_count == 1
    end)
  end

  defp await(predicate, deadline) do
    if predicate.() do
      :ok
    else
      assert System.monotonic_time(:millisecond) < deadline, "后台自动发布未在 10s 内结清"
      Process.sleep(50)
      await(predicate, deadline)
    end
  end
end
