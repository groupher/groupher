Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostVotesTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Performance
  alias Performance.SqlCase
  @moduletag :performance

  @tag scenario_case: "post.upvote/first"
  test "adds a vote and verifies the public count" do
    fixture = fixture()
    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/first", 1)
  end

  @tag scenario_case: "post.upvote/replay"
  test "replays a confirmed upvote with the same ID" do
    fixture = fixture()
    issue(fixture, "UpvotePost", "upvotePost")
    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/replay", 1)
  end

  @tag scenario_case: "post.undo-upvote/first"
  test "withdraws a vote and verifies the public count" do
    measure(with_vote(), "UndoUpvotePost", "undoUpvotePost", "post.undo-upvote/first", 0)
  end

  @tag scenario_case: "post.undo-upvote/replay"
  test "replays a confirmed withdrawal with the same ID" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    measure(fixture, "UndoUpvotePost", "undoUpvotePost", "post.undo-upvote/replay", 0)
  end

  @tag scenario_case: "post.upvote/stable"
  test "adds a vote after an earlier published vote and withdrawal" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    publish()
    measure(renew_command(fixture), "UpvotePost", "upvotePost", "post.upvote/stable", 1)
  end

  @tag scenario_case: "post.upvote/duplicate"
  test "reports unchanged for a new command on an existing vote" do
    measure(with_vote(), "UpvotePost", "upvotePost", "post.upvote/duplicate", 1, "UNCHANGED")
  end

  @tag scenario_case: "post.undo-upvote/duplicate"
  test "reports unchanged for a new command after withdrawal" do
    fixture = with_vote()
    issue(fixture, "UndoUpvotePost", "undoUpvotePost")
    publish()

    measure(
      renew_command(fixture),
      "UndoUpvotePost",
      "undoUpvotePost",
      "post.undo-upvote/duplicate",
      0,
      "UNCHANGED"
    )
  end

  @tag scenario_case: "post.upvote/interleaved-replay"
  test "replays the original outcome with current withdrawn state" do
    fixture = fixture()
    issue(fixture, "UpvotePost", "upvotePost")
    issue(renew_command(fixture), "UndoUpvotePost", "undoUpvotePost")
    measure(fixture, "UpvotePost", "upvotePost", "post.upvote/interleaved-replay", 0)
  end

  defp renew_command(fixture), do: put_in(fixture.variables.commandId, Ecto.UUID.generate())

  defp fixture do
    {community, post, _, user} = mock_article(:post)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }

    %{
      post: post,
      conn: simu_conn(:user, user),
      variables: %{article: path, commandId: Ecto.UUID.generate()}
    }
  end

  defp with_vote do
    fixture = fixture()
    issue(fixture, "UpvotePost", "upvotePost")
    publish()
    put_in(fixture.variables.commandId, Ecto.UUID.generate())
  end

  defp issue(fixture, operation, field) do
    response = gq_mutation(fixture.conn, SqlCase.document(operation), fixture.variables)
    assert is_map(response) and Map.has_key?(response, "interactionState"), field
    response
  end

  defp measure(fixture, operation, field, key, expected, outcome \\ "CHANGED") do
    public_before =
      CMS.Interactions.counts([fixture.post])[{:post, fixture.post.id}].upvotes_count

    {data, sample} = SqlCase.request(fixture.conn, operation, fixture.variables)
    assert sample.status == "collected", inspect(Map.take(sample, [:status, :unattributed]))
    result = data[field]
    assert result["commandId"] == fixture.variables.commandId
    assert result["reactionOutcome"] == outcome
    assert result["interactionState"]["viewerHasUpvoted"] == (expected == 1)
    assert result["articleStats"]["upvotesCount"] == public_before
    publish()

    {:ok, post} =
      read_article(
        fixture.variables.article.community,
        :post,
        fixture.variables.article.innerId
      )

    assert CMS.Interactions.counts([post])[{:post, post.id}].upvotes_count == expected
    SqlCase.publish(key, sample, %{identity: "signed-in", size: 1})
  end

  defp publish do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
  end
end
