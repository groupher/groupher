Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.CommentVotesTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase

  @moduletag :performance

  @tag scenario_case: "comment.upvote/first"
  test "records member upvote and independent guest visibility" do
    fixture = fixture()

    assert mutation_error?(
             simu_conn(:guest),
             SqlCase.document("UpvoteComment"),
             fixture.variables,
             4301
           )

    measure(fixture, "UpvoteComment", "upvoteComment", "comment.upvote/first", 1)
  end

  @tag scenario_case: "comment.upvote/replay"
  test "replays the same command without changing the comment count or revision" do
    fixture = fixture()
    first = issue(fixture)
    replay = measure(fixture, "UpvoteComment", "upvoteComment", "comment.upvote/replay", 1)
    assert replay["commentInteractionRevision"] == first["commentInteractionRevision"]
  end

  @tag scenario_case: "comment.upvote/duplicate"
  test "a new command ID cannot count the same member twice" do
    fixture = fixture()
    first = issue(fixture)
    fixture = put_in(fixture.variables.commandId, Ecto.UUID.generate())
    duplicate = measure(fixture, "UpvoteComment", "upvoteComment", "comment.upvote/duplicate", 1)
    assert duplicate["commentInteractionRevision"] == first["commentInteractionRevision"]
  end

  @tag scenario_case: "comment.upvote/undo"
  test "withdraws the comment vote and reads the original count as a guest" do
    fixture = fixture()
    issue(fixture)
    fixture = put_in(fixture.variables.commandId, Ecto.UUID.generate())
    measure(fixture, "UndoUpvoteComment", "undoUpvoteComment", "comment.upvote/undo", 0)
  end

  defp fixture do
    {community, post, _, author} = mock_article(:post)
    {:ok, voter} = db_insert(:user)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        author,
        Ecto.UUID.generate()
      )

    path = comment_path(community, post, :post, comment)

    %{
      conn: simu_conn(:user, voter),
      inner_id: to_string(comment.inner_id),
      variables: %{comment: path, commandId: Ecto.UUID.generate()}
    }
  end

  defp issue(fixture) do
    gq_mutation(fixture.conn, SqlCase.document("UpvoteComment"), fixture.variables)
  end

  defp measure(fixture, operation, field, key, count) do
    {data, sample} = SqlCase.request(fixture.conn, operation, fixture.variables)
    result = Map.fetch!(data, field)
    assert result["innerId"] == fixture.inner_id
    assert result["upvotesCount"] == 0
    assert result["viewerHasUpvoted"] == (count == 1)

    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()

    guest =
      gq_query(simu_conn(:guest), SqlCase.document("OneComment"), %{
        comment: fixture.variables.comment
      })

    assert guest["innerId"] == fixture.inner_id
    assert guest["upvotesCount"] == count
    refute guest["viewerHasUpvoted"]
    SqlCase.publish(key, sample, %{identity: "signed-in", size: 1})
    result
  end
end
