Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.InteractionS3EntriesTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase

  @moduletag :performance

  @tag scenario_case: "post.emotion/matrix"
  test "Post emotion first, replay, independent dimensions and undo" do
    emotions(:post, "post.emotion/matrix")
  end

  @tag scenario_case: "blog.upvote/matrix"
  test "Blog vote first, replay and undo" do
    votes(:blog, "blog.upvote/matrix")
  end

  @tag scenario_case: "blog.emotion/matrix"
  test "Blog emotion first, replay, independent dimensions and undo" do
    emotions(:blog, "blog.emotion/matrix")
  end

  @tag scenario_case: "blog.collect/matrix"
  test "Blog collect first, replay and remove" do
    collects(:blog, "blog.collect/matrix")
  end

  @tag scenario_case: "changelog.upvote/matrix"
  test "Changelog vote first, replay and undo" do
    votes(:changelog, "changelog.upvote/matrix")
  end

  @tag scenario_case: "changelog.emotion/matrix"
  test "Changelog emotion first, replay, independent dimensions and undo" do
    emotions(:changelog, "changelog.emotion/matrix")
  end

  @tag scenario_case: "changelog.collect/matrix"
  test "Changelog collect first, replay and remove" do
    collects(:changelog, "changelog.collect/matrix")
  end

  @tag scenario_case: "doc.upvote/matrix"
  test "Doc vote first, replay and undo" do
    votes(:doc, "doc.upvote/matrix")
  end

  @tag scenario_case: "doc.emotion/matrix"
  test "Doc emotion first, replay, independent dimensions and undo" do
    emotions(:doc, "doc.emotion/matrix")
  end

  @tag scenario_case: "doc.collect/matrix"
  test "Doc collect first, replay and remove" do
    collects(:doc, "doc.collect/matrix")
  end

  defp fixture(thread) do
    {community, article, _, _author} = mock_article(thread)
    assert {:ok, actor} = db_insert(:user)

    path = %{
      community: community.slug,
      thread: String.upcase(to_string(thread)),
      innerId: to_string(article_inner_id(article, community))
    }

    %{article: article, actor: actor, conn: simu_conn(:user, actor), path: path, thread: thread}
  end

  defp votes(thread, key) do
    fixture = fixture(thread)
    suffix = thread |> to_string() |> String.capitalize()
    variables = %{article: fixture.path, commandId: Ecto.UUID.generate()}
    add = "Upvote" <> suffix
    undo = "UndoUpvote" <> suffix

    for stage <- ["first", "replay"] do
      result = measure(fixture, add, variables, key, stage)
      assert result["reactionOutcome"] == "CHANGED"
      assert result["interactionState"]["viewerHasUpvoted"]
    end

    duplicate = measure(fixture, add, renew(variables), key, "duplicate")
    assert duplicate["reactionOutcome"] == "UNCHANGED"
    undone = measure(fixture, undo, renew(variables), key, "undo")
    assert undone["reactionOutcome"] == "CHANGED"
    refute undone["interactionState"]["viewerHasUpvoted"]
    replay = measure(fixture, add, variables, key, "interleaved-replay")
    assert replay["reactionOutcome"] == "CHANGED"
    refute replay["interactionState"]["viewerHasUpvoted"]
    publish()

    assert CMS.Interactions.counts([fixture.article])[{thread, fixture.article.id}].upvotes_count ==
             0
  end

  defp emotions(thread, key) do
    fixture = fixture(thread)
    suffix = thread |> to_string() |> String.capitalize()
    vars = %{article: fixture.path, emotion: "BEER", commandId: Ecto.UUID.generate()}
    add = "EmotionTo" <> suffix
    undo = "UndoEmotionTo" <> suffix

    for stage <- ["first", "replay"] do
      result = measure(fixture, add, vars, key, stage)
      assert result["reactionOutcome"] == "CHANGED"
      assert result["interactionState"]["viewerEmotion"] == "BEER"
    end

    duplicate = measure(fixture, add, renew(vars), key, "duplicate")
    assert duplicate["reactionOutcome"] == "UNCHANGED"
    result = measure(fixture, undo, renew(vars), key, "undo")
    assert result["reactionOutcome"] == "CHANGED"
    assert result["interactionState"]["viewerEmotion"] == nil
    result = measure(fixture, add, %{renew(vars) | emotion: "HEART"}, key, "switch")
    assert result["interactionState"]["viewerEmotion"] == "HEART"
    replay = measure(fixture, add, vars, key, "interleaved-replay")
    assert replay["reactionOutcome"] == "CHANGED"
    assert replay["interactionState"]["viewerEmotion"] == "HEART"
    publish()

    assert Repo.all(
             from(e in CMS.Model.ArticleUserEmotion,
               where: e.article_id == ^fixture.article.id and e.user_id == ^fixture.actor.id,
               select: e.emotion
             )
           ) == ["heart"]
  end

  defp collects(thread, key) do
    fixture = fixture(thread)
    assert {:ok, folder} = Accounts.CollectFolders.create(%{title: "S3 folder"}, fixture.actor)
    vars = %{article: fixture.path, folderId: folder.id, commandId: Ecto.UUID.generate()}

    for stage <- ["first", "replay"] do
      result = measure(fixture, "AddToCollect", vars, key, stage)
      assert result["folder"]["totalCount"] == 1
      assert result["interactionState"]["viewerHasCollected"]
    end

    result = measure(fixture, "RemoveFromCollect", renew(vars), key, "undo")
    assert result["folder"]["totalCount"] == 0
    refute result["interactionState"]["viewerHasCollected"]
    publish()

    assert CMS.Interactions.counts([fixture.article])[{thread, fixture.article.id}].collects_count ==
             0
  end

  defp measure(fixture, operation, variables, key, stage) do
    {data, sample} = SqlCase.request(fixture.conn, operation, variables)
    assert sample.errorCodes == []
    assert sample.status == "collected"
    <<initial::binary-size(1), rest::binary>> = operation
    field = String.downcase(initial) <> rest
    result = Map.fetch!(data, field)
    assert result["articleStats"]["community"] == fixture.path.community
    assert result["interactionState"]["innerId"] == fixture.path.innerId
    SqlCase.publish(key, sample, %{identity: "signed-in", stage: stage})
    result
  end

  defp renew(vars), do: %{vars | commandId: Ecto.UUID.generate()}

  defp publish do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
  end
end
