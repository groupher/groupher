Code.require_file("../../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../../scripts/experiments/interaction-a0/prior-state.exs", __DIR__)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/capture.exs",
  __DIR__
)

Code.require_file(
  "../../../../../../scripts/experiments/interaction-a0/diagnostics/paths.exs",
  __DIR__
)

defmodule InteractionA0.Diagnostics.CandidateAuditTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import Phoenix.ConnTest
  import Plug.Conn
  import GroupherServer.Support.Factory
  import GroupherServer.Test.ConnSimulator
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{ArticleBinding, ArticleUpvote, CommandReceipt}
  alias InteractionA0.Diagnostics.Capture
  @endpoint InteractionA0.Diagnostics.Endpoint
  @variant Map.fetch!(
             %{
               "original" => :original,
               "identity" => :identity,
               "stats" => :stats,
               "combined" => :combined,
               "fact_fused" => :fact_fused
             },
             System.get_env("D12_VARIANT", "fact_fused")
           )
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 180_000
  @group if(System.get_env("D12_GROUP") == "g0-sql", do: :g0, else: :g1)

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    :ok
  end

  test "真实完整GraphQL首写撤销重放无变化拒绝与逐条SQL" do
    {:ok, owner} = new_user()
    {:ok, actor} = new_user()
    {:ok, community} = mock_community(owner)
    {_, article, _, _} = mock_article(:post, community, owner)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    path = %{community: community.slug, thread: "POST", innerId: to_string(binding.inner_id)}
    {:ok, _} = InteractionA0.PriorState.template(article, actor)
    add_id = Ecto.UUID.generate()

    added = sample("first_add", actor, path, "UpvotePost", add_id)
    assert result(added, "upvotePost")["reactionOutcome"] == "CHANGED"
    assert result(added, "upvotePost")["interactionState"]["viewerHasUpvoted"]
    assert count(article, actor) == 1
    replay = sample("same_command_replay", actor, path, "UpvotePost", add_id)
    assert result(replay, "upvotePost")["reactionOutcome"] == "CHANGED"
    assert count(article, actor) == 1
    duplicate = sample("new_command_unchanged", actor, path, "UpvotePost", Ecto.UUID.generate())
    assert result(duplicate, "upvotePost")["reactionOutcome"] == "UNCHANGED"
    removed = sample("first_remove", actor, path, "UndoUpvotePost", Ecto.UUID.generate())
    refute result(removed, "undoUpvotePost")["interactionState"]["viewerHasUpvoted"]
    assert count(article, actor) == 0
    guest = sample("anonymous_rejection", nil, path, "UpvotePost", Ecto.UUID.generate())
    assert guest["errors"] not in [nil, []]

    missing =
      sample(
        "target_missing",
        actor,
        %{path | innerId: "99999999"},
        "UpvotePost",
        Ecto.UUID.generate()
      )

    assert missing["errors"] not in [nil, []]

    for n <- 1..20 do
      for {op, field, active} <- [
            {"UpvotePost", "upvotePost", true},
            {"UndoUpvotePost", "undoUpvotePost", false}
          ] do
        body = sample("steady_#{op}_#{n}", actor, path, op, Ecto.UUID.generate())
        assert result(body, field)["reactionOutcome"] == "CHANGED"
        assert result(body, field)["interactionState"]["viewerHasUpvoted"] == active
        assert count(article, actor) == if(active, do: 1, else: 0)
      end
    end

    assert Repo.aggregate(from(r in CommandReceipt, where: r.resource_id == ^article.id), :count) >=
             43
  end

  defp result(body, field) do
    assert body["errors"] in [nil, []], inspect(body["errors"])
    body["data"][field]
  end

  defp sample(label, actor, path, operation, command) do
    document =
      File.read!(Path.join(System.fetch_env!("SCENARIO_GRAPHQL_DIR"), operation <> ".graphql"))

    {body, evidence} =
      Capture.capture(label, fn ->
        Repo.checkout(fn ->
          Capture.mark("outer_checkout_acquired")
          conn = if actor, do: simu_conn(:user, actor), else: simu_conn(:guest)
          Capture.mark("test_connection_built")
          conn = conn |> put_private(:a0_group, @group) |> put_private(:d12_variant, @variant)

          conn =
            post(conn, "/graphql", %{
              query: document,
              operationName: operation,
              variables: %{article: path, commandId: command}
            })

          Capture.mark("response_received")
          body = json_response(conn, 200)
          Capture.mark("response_decoded")
          body
        end)
      end)

    evidence =
      Map.merge(evidence, %{
        group: System.get_env("D12_GROUP", "g1"),
        variant: @variant,
        operation: operation,
        error_codes: Enum.map(body["errors"] || [], &get_in(&1, ["extensions", "code"])),
        background: "disabled_for_serial_diagnostic_only",
        response: body
      })

    File.write!(System.fetch_env!("D12_AUDIT_REPORT"), Jason.encode!(evidence) <> "\n", [:append])
    body
  end

  defp count(article, actor) do
    Repo.aggregate(
      from(f in ArticleUpvote, where: f.article_id == ^article.id and f.user_id == ^actor.id),
      :count
    )
  end

  defp new_user do
    key = Ecto.UUID.generate() |> String.replace("-", "")

    db_insert(
      :user,
      mock_attrs(:user, %{login: "d12" <> String.slice(key, 0, 15), email: key <> "@example.test"})
    )
  end
end
