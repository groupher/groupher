Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.CommentEmotionsTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{CMS, Performance, Repo}
  alias Performance.SqlCase
  alias CMS.Model.CommentUserEmotion
  @moduletag :performance

  @tag scenario_case: "comment.emotion/first"
  test "records a member emotion and independently reads public count without viewer membership" do
    fixture = fixture()

    assert mutation_error?(
             simu_conn(:guest),
             SqlCase.document("EmotionToComment"),
             fixture.variables,
             4301
           )

    result = measure(fixture, "EmotionToComment", "emotionToComment", "comment.emotion/first", 1)
    assert result["reactionOutcome"] == "CHANGED"
  end

  @tag scenario_case: "comment.emotion/replay"
  test "replays one command without advancing the public reaction revision" do
    fixture = fixture()
    first = issue(fixture)
    result = measure(fixture, "EmotionToComment", "emotionToComment", "comment.emotion/replay", 1)
    assert result["reactionOutcome"] == "CHANGED"
    assert result["commentInteractionRevision"] == first["commentInteractionRevision"]
  end

  @tag scenario_case: "comment.emotion/duplicate"
  test "a new command cannot add the same emotion Fact twice" do
    fixture = fixture()
    first = issue(fixture)
    fixture = put_in(fixture.variables.commandId, Ecto.UUID.generate())

    result =
      measure(fixture, "EmotionToComment", "emotionToComment", "comment.emotion/duplicate", 1)

    assert result["reactionOutcome"] == "UNCHANGED"
    assert result["commentInteractionRevision"] == first["commentInteractionRevision"]
  end

  @tag scenario_case: "comment.emotion/undo"
  test "removes one emotion and verifies zero public count as a separate guest" do
    fixture = fixture()
    issue(fixture)
    fixture = put_in(fixture.variables.commandId, Ecto.UUID.generate())

    result =
      measure(fixture, "UndoEmotionToComment", "undoEmotionToComment", "comment.emotion/undo", 0)

    assert result["reactionOutcome"] == "CHANGED"
  end

  @tag scenario_case: "comment.emotion/switch"
  test "independent emotion dimensions and replay preserve current membership" do
    fixture = fixture()
    assert issue(fixture)["reactionOutcome"] == "CHANGED"
    beer = %{fixture.variables | emotion: "BEER", commandId: Ecto.UUID.generate()}
    {data, sample} = SqlCase.request(fixture.conn, "EmotionToComment", beer)
    result = data["emotionToComment"]
    assert result["reactionOutcome"] == "CHANGED"

    assert Enum.sort(for e <- result["emotions"], e["viewerHasReacted"], do: e["type"]) == [
             "BEER",
             "HEART"
           ]

    SqlCase.publish("comment.emotion/switch", sample, %{identity: "signed-in", size: 1})

    undo = %{fixture.variables | commandId: Ecto.UUID.generate()}
    {data, _sample} = SqlCase.request(fixture.conn, "UndoEmotionToComment", undo)
    assert data["undoEmotionToComment"]["reactionOutcome"] == "CHANGED"
    replay = issue(fixture)
    assert replay["reactionOutcome"] == "CHANGED"

    assert Enum.sort(for e <- replay["emotions"], e["viewerHasReacted"], do: e["type"]) == [
             "BEER"
           ]

    assert Repo.all(
             from(f in CommentUserEmotion,
               where: f.comment_id == ^fixture.comment_id and f.user_id == ^fixture.actor_id,
               select: f.emotion
             )
           ) == ["beer"]

    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()

    guest =
      gq_query(simu_conn(:guest), SqlCase.document("OneComment"), %{
        comment: fixture.variables.comment
      })

    assert Enum.any?(guest["emotions"], &(&1["type"] == "BEER" and &1["count"] == 1))
    refute Enum.any?(guest["emotions"], &(&1["type"] == "HEART"))
  end

  defp fixture do
    {community, post, _, author} = mock_article(:post)
    {:ok, actor} = db_insert(:user)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        author,
        Ecto.UUID.generate()
      )

    %{
      conn: simu_conn(:user, actor),
      comment_id: comment.id,
      actor_id: actor.id,
      inner_id: to_string(comment.inner_id),
      variables: %{
        comment: comment_path(community, post, :post, comment),
        emotion: "HEART",
        commandId: Ecto.UUID.generate()
      }
    }
  end

  defp issue(fixture) do
    gq_mutation(fixture.conn, SqlCase.document("EmotionToComment"), fixture.variables)
  end

  defp measure(fixture, operation, field, key, count) do
    {data, sample} = SqlCase.request(fixture.conn, operation, fixture.variables)
    result = Map.fetch!(data, field)
    assert result["innerId"] == fixture.inner_id
    emotion = Enum.find(result["emotions"], &(&1["type"] == "HEART"))

    if count == 0 do
      assert is_nil(emotion)
    else
      assert emotion["count"] == 0
      assert emotion["viewerHasReacted"]
    end

    assert Repo.aggregate(
             from(f in CommentUserEmotion,
               where:
                 f.comment_id == ^fixture.comment_id and f.user_id == ^fixture.actor_id and
                   f.emotion == "heart"
             ),
             :count
           ) == count

    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()

    guest =
      gq_query(simu_conn(:guest), SqlCase.document("OneComment"), %{
        comment: fixture.variables.comment
      })

    assert guest["innerId"] == fixture.inner_id
    public = Enum.find(guest["emotions"], &(&1["type"] == "HEART"))

    if count == 0 do
      assert is_nil(public)
    else
      assert public["count"] == 1
      refute public["viewerHasReacted"]
    end

    SqlCase.publish(key, sample, %{identity: "signed-in", size: 1})
    result
  end
end
