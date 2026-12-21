Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostCollectionTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias Accounts.Model.CollectFolderEntry
  alias GroupherServer.Performance
  alias Performance.SqlCase

  @moduletag :performance

  @tag scenario_case: "post.collect/first"
  test "adds a Post to a collection and reads the count without the collector context" do
    fixture = fixture()

    assert mutation_error?(
             simu_conn(:guest),
             SqlCase.document("AddToCollect"),
             fixture.variables,
             4301
           )

    measure(fixture, "AddToCollect", "addToCollect", "post.collect/first", 1)
  end

  @tag scenario_case: "post.collect/replay"
  test "same-command replay returns the committed collection result" do
    fixture = fixture()
    first = issue(fixture)
    replay = measure(fixture, "AddToCollect", "addToCollect", "post.collect/replay", 1)
    assert replay["commandId"] == first["commandId"]
    assert revision(replay) == revision(first)
  end

  @tag scenario_case: "post.collect/duplicate"
  test "a second command adding the same Post preserves one entry and one public collect" do
    fixture = fixture()
    issue(fixture)
    publish()
    variables = %{fixture.variables | commandId: Ecto.UUID.generate()}

    {data, sample} =
      SqlCase.request(fixture.conn, "AddToCollect", variables, expected_error: 4702)

    assert get_in(data, ["addToCollect"]) == nil
    assert sample.errorCodes == [4702]

    assert 1 ==
             Repo.aggregate(
               from(entry in CollectFolderEntry, where: entry.folder_id == ^variables.folderId),
               :count
             )

    assert_public_count(variables.article, 1)
    SqlCase.publish("post.collect/duplicate", sample, %{identity: "collector", size: 1})
  end

  @tag scenario_case: "post.collect/remove"
  test "removes a Post from the collection and clears the viewer state" do
    fixture = fixture()
    issue(fixture)
    publish()
    fixture = put_in(fixture.variables.commandId, Ecto.UUID.generate())
    measure(fixture, "RemoveFromCollect", "removeFromCollect", "post.collect/remove", 0)
  end

  defp fixture do
    {community, post, _, _} = mock_article(:post)
    {:ok, collector} = db_insert(:user)
    {:ok, folder} = Accounts.CollectFolders.create(%{title: "Scenario folder"}, collector)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }

    %{
      conn: simu_conn(:user, collector),
      variables: %{article: path, folderId: folder.id, commandId: Ecto.UUID.generate()}
    }
  end

  defp issue(fixture) do
    gq_mutation(fixture.conn, SqlCase.document("AddToCollect"), fixture.variables)
  end

  defp measure(fixture, operation, field, key, count) do
    published_before = public_count(fixture.variables.article)
    {data, sample} = SqlCase.request(fixture.conn, operation, fixture.variables)
    result = Map.fetch!(data, field)
    assert get_in(result, ["folder", "totalCount"]) == count
    assert get_in(result, ["folder", "meta", "postCount"]) == count
    assert get_in(result, ["articleStats", "collectsCount"]) == published_before
    assert get_in(result, ["interactionState", "viewerHasCollected"]) == (count == 1)

    publish()
    assert_public_count(fixture.variables.article, count)
    SqlCase.publish(key, sample, %{identity: "collector", size: 1})
    result
  end

  defp assert_public_count(path, count), do: assert(public_count(path) == count)

  defp public_count(path) do
    assert {:ok, post} = read_article(path.community, :post, path.innerId)
    CMS.Interactions.counts([post])[{:post, post.id}].collects_count
  end

  defp publish do
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
  end

  defp revision(result), do: get_in(result, ["articleStats", "interactionRevision"])
end
