Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/paths.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/capture.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/test-support.exs",
  __DIR__
)

defmodule InteractionA0.Diagnostics.ReadContractTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory
  alias GroupherServer.Repo

  alias GroupherServer.CMS.Model.{
    ArticleBinding,
    ArticleStats,
    ArticleUpvote,
    PostEmotionInfo,
    PostReactionInfo
  }

  alias InteractionA0.Diagnostics.{Capture, TestSupport}
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 120_000

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  test "没有ReactionInfo的真正首次互动仍返回完整选集" do
    for variant <- [:original, :combined, :fact_fused] do
      owner = TestSupport.user()
      actor = TestSupport.user()
      {:ok, community} = mock_community(owner)
      {_, article, _, _} = mock_article(:post, community, owner)
      binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
      refute Repo.exists?(from(p in PostReactionInfo, where: p.article_id == ^article.id))

      docs =
        Map.new(["UpvotePost", "UndoUpvotePost"], fn op ->
          {op, File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), op <> ".graphql"))}
        end)

      f = %{
        owner: owner,
        actor: actor,
        community: community,
        article: article,
        path: %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)},
        documents: docs
      }

      {result, trace} =
        Capture.capture("cold_first/#{variant}", fn -> TestSupport.request(f, variant, :add) end)

      response = TestSupport.ok(result, :add)
      assert response["reactionOutcome"] == "CHANGED"
      assert response["interactionState"]["viewerHasUpvoted"]
      refute response["interactionState"]["viewerHasCollected"]
      assert response["articleStats"]["upvotesCount"] == 0
      refute Repo.exists?(from(p in PostReactionInfo, where: p.article_id == ^article.id))

      assert Repo.exists?(
               from(a in ArticleUpvote,
                 where: a.article_id == ^article.id and a.user_id == ^actor.id
               )
             )

      publish(%{case: "cold_first", variant: variant, trace: trace, response: response})
    end
  end

  test "非零公开字段及收藏表情私人快照在全部变体一致" do
    f = TestSupport.fixture()

    Repo.update_all(
      from(p in PostReactionInfo,
        where: p.article_id == ^f.article.id,
        update: [
          set: [
            collects_count: 1,
            collected_user_ids: fragment("rb64_build(ARRAY[?]::bigint[])", ^f.actor.id)
          ]
        ]
      ),
      []
    )

    Repo.update_all(from(s in ArticleStats, where: s.article_id == ^f.article.id),
      set: [
        views: 12,
        views_revision: 5,
        comments_count: 7,
        comments_revision: 3,
        comments_participants_count: 2
      ]
    )

    emotion = Repo.insert!(%PostEmotionInfo{article_id: f.article.id, emotion: "heart"})

    Repo.update_all(
      from(e in PostEmotionInfo,
        where: e.id == ^emotion.id,
        update: [
          set: [users_count: 1, user_ids: fragment("rb64_build(ARRAY[?]::bigint[])", ^f.actor.id)]
        ]
      ),
      []
    )

    results =
      for variant <- [:original, :identity, :stats, :combined, :fact_fused] do
        Repo.delete_all(
          from(a in ArticleUpvote,
            where: a.article_id == ^f.article.id and a.user_id == ^f.actor.id
          )
        )

        result = TestSupport.request(f, variant, :add) |> TestSupport.ok(:add)
        assert result["interactionState"]["viewerHasUpvoted"]
        assert result["interactionState"]["viewerHasCollected"]
        assert result["interactionState"]["viewerEmotion"] == "HEART"
        assert result["articleStats"]["commentsCount"] == 7
        assert result["articleStats"]["views"] == 12
        assert result["articleStats"]["collectsCount"] == 1

        publish(%{
          case: "populated_projection",
          variant: variant,
          response: result,
          fixture_scope: "受控投影字段，真实GraphQL点赞；不是收藏或表情生产者验收"
        })

        Map.delete(result, "commandId")
      end

    assert length(Enum.uniq(results)) == 1
  end

  test "详细采样干扰独立配对，不混入正常吞吐" do
    f = TestSupport.fixture()
    TestSupport.ok(TestSupport.request(f, :fact_fused, :add), :add)
    TestSupport.ok(TestSupport.request(f, :fact_fused, :remove), :remove)

    run = fn ->
      for _ <- 1..12, operation <- [:add, :remove] do
        result = TestSupport.request(f, :fact_fused, operation)
        assert TestSupport.ok(result, operation)["reactionOutcome"] == "CHANGED"
        elem(result, 1)
      end
    end

    for repeat <- 1..3, enabled <- if(repeat == 2, do: [true, false], else: [false, true]) do
      started = System.monotonic_time(:microsecond)

      {rows, trace} =
        if enabled do
          Capture.capture("instrumentation/#{repeat}/enabled", run)
        else
          {run.(), nil}
        end

      total_us = System.monotonic_time(:microsecond) - started

      publish(%{
        case: "instrumentation_overhead",
        repeat: repeat,
        enabled: enabled,
        responses: rows,
        trace: trace,
        total_wall_us_including_optional_post_request_plans: total_us,
        response_region_us: if(trace, do: trace.elapsed_us, else: total_us),
        scope: "24次已预热同用户加撤；仅估计诊断干扰，不是正常吞吐或生产容量"
      })
    end
  end

  defp publish(record) do
    File.write!(System.fetch_env!("D12_READ_CONTRACT_REPORT"), Jason.encode!(record) <> "\n", [
      :append
    ])
  end
end
