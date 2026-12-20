Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/diagnostics/paths.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/diagnostics/capture.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/diagnostics/test-support.exs", __DIR__)

defmodule InteractionA0.Diagnostics.CandidateIsolationTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias GroupherServer.Repo
  alias GroupherServer.CMS.Model.{ArticleUpvote, CommandReceipt, CommunityLifecycle}
  alias InteractionA0.Diagnostics.TestSupport, as: Support

  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 120_000

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  for variant <- [:combined, :fact_fused] do
    test "#{variant} 当前Fact、Receipt、并发及用户和社区隔离" do
      variant = unquote(variant)
      f = Support.fixture()
      other = Support.fixture()
      other_actor = %{f | actor: other.actor}
      id = Ecto.UUID.generate()

      added = Support.request(f, variant, :add, command_id: id) |> Support.ok(:add)
      assert added["reactionOutcome"] == "CHANGED"
      assert added["interactionState"]["viewerHasUpvoted"] == active?(f)
      assert active?(f)
      assert added["articleStats"]["upvotesCount"] == 0
      refute active?(other_actor)
      refute active?(other)

      removed = Support.request(f, variant, :remove) |> Support.ok(:remove)
      refute removed["interactionState"]["viewerHasUpvoted"]
      refute active?(f)
      replayed = Support.request(f, variant, :add, command_id: id) |> Support.ok(:add)
      assert replayed["reactionOutcome"] == "CHANGED"
      refute replayed["interactionState"]["viewerHasUpvoted"]
      refute active?(f)

      for _ <- 1..3 do
        assert (Support.request(f, variant, :add) |> Support.ok(:add))["interactionState"]["viewerHasUpvoted"]
        assert active?(f)
        refute (Support.request(f, variant, :remove) |> Support.ok(:remove))["interactionState"]["viewerHasUpvoted"]
        refute active?(f)
      end

      commands =
        Enum.map(1..8, fn n ->
          {if(rem(n, 2) == 0, do: :add, else: :remove), Ecto.UUID.generate()}
        end)

      commands
      |> Task.async_stream(
        fn {operation, command} ->
          result = request_retry(f, variant, operation, command, 0)
          assert result["reactionOutcome"] in ["CHANGED", "UNCHANGED"]
          command
        end,
        max_concurrency: 4,
        timeout: 60_000
      )
      |> Enum.each(fn {:ok, command} ->
        assert Repo.aggregate(from(r in CommandReceipt, where: r.command_id == ^command), :count) == 1
      end)

      # Once writes have quiesced, replay presents the actual current Fact.
      current = Support.request(f, variant, :add, command_id: id) |> Support.ok(:add)
      assert current["interactionState"]["viewerHasUpvoted"] == active?(f)
      refute active?(other_actor)
      refute active?(other)

      # Same command ID by another actor must not replay the first actor's Fact.
      with_other = Support.request(other_actor, variant, :add, command_id: id) |> Support.ok(:add)
      assert with_other["interactionState"]["viewerHasUpvoted"]
      assert active?(other_actor)
      refute active?(other)

      # A wrong community/path cannot operate on the original article.
      invalid = %{f | path: %{f.path | community: other.community.slug, innerId: "99999999"}}
      {body, _} = Support.request(invalid, variant, :add)
      assert body["errors"] not in [nil, []]

      Repo.update_all(from(l in CommunityLifecycle, where: l.community_id == ^f.community.id),
        set: [state: :read_only]
      )
      denied_id = Ecto.UUID.generate()
      {denied, _} = Support.request(f, variant, :remove, command_id: denied_id)
      assert denied["errors"] not in [nil, []]
      refute Repo.exists?(from(r in CommandReceipt, where: r.command_id == ^denied_id))
      assert active?(other_actor)
      refute active?(other)
    end
  end

  defp request_retry(f, variant, operation, command, retries) do
    {body, _} = Support.request(f, variant, operation, command_id: command)

    case body["errors"] do
      [error] ->
        assert error["extensions"]["code"] == 4635
        assert error["extensions"]["retryable"] == true
        refute Repo.exists?(from(r in CommandReceipt, where: r.command_id == ^command))
        assert retries < 10
        Process.sleep(min(20, Integer.pow(2, retries)))
        request_retry(f, variant, operation, command, retries + 1)

      _ ->
        Support.ok(body, operation)
    end
  end

  defp active?(f) do
    Repo.exists?(from(a in ArticleUpvote,
      where: a.article_id == ^f.article.id and a.user_id == ^f.actor.id
    ))
  end
end
