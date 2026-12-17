Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostWorkingCopyTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias Accounts.Model.User
  alias CMS.Model.{ArticlePublic, ArticleSnapshot, ArticleWorkingCopy}
  alias GroupherServer.Performance
  alias Performance.SqlCase
  alias Test.ArticleContentFixture

  @moduletag :performance
  @dimensions %{identity: "owner-service", size: 1}

  @publish_document """
  mutation PublishArticle($articleId: ID!, $community: String!, $source: ArticleWorkingCopySourceInput!, $expectedPublicSnapshotId: ID, $commandId: ID!) {
    publishArticle(articleId: $articleId, community: $community, source: $source, expectedPublicSnapshotId: $expectedPublicSnapshotId, commandId: $commandId) {
      articleId snapshotId title
    }
  }
  """

  @tag scenario_case: "post.create/draft"
  test "creates a working copy without publishing a guest-visible Post" do
    fixture = fixture()
    {draft, sample} = create(fixture)
    assert draft["revision"] == 1
    assert draft["bodyJson"] =~ "Private draft"
    refute Repo.get_by(ArticlePublic, article_id: draft["articleId"])
    assert snapshot_count(draft["articleId"]) == 1
    SqlCase.publish("post.create/draft", sample, @dimensions)
  end

  @tag scenario_case: "post.edit/unpublished-revision"
  test "edits a published Post without changing the guest-visible snapshot" do
    fixture = fixture()
    {draft, _} = create(fixture)
    {public, _} = publish(fixture, draft, nil)
    {edited, sample} = edit(fixture, draft, "Private revision")
    assert edited["revision"] == draft["revision"] + 1
    assert edited["bodyJson"] =~ "Private revision"
    assert_public(fixture, public, 2)
    SqlCase.publish("post.edit/unpublished-revision", sample, @dimensions)
  end

  @tag scenario_case: "post.publish/from-working-copy"
  test "publishes a private working copy and reads the new public snapshot" do
    fixture = fixture()
    {draft, _} = create(fixture)
    {public, sample} = publish(fixture, draft, nil)
    assert public["title"] == "Private draft"
    assert_public(fixture, public, 1)
    SqlCase.publish("post.publish/from-working-copy", sample, @dimensions)
  end

  @tag scenario_case: "post.publish/republish"
  test "publishes an edited working copy over the expected public snapshot" do
    fixture = fixture()
    {draft, _} = create(fixture)
    {first, _} = publish(fixture, draft, nil)
    {edited, _} = edit(fixture, draft, "Private revision")
    open_publish_window(fixture.actor)
    {second, sample} = publish(fixture, edited, first["snapshotId"])
    assert second["title"] == "Private revision"
    assert second["snapshotId"] != first["snapshotId"]
    assert_public(fixture, second, 2)
    SqlCase.publish("post.publish/republish", sample, @dimensions)
  end

  @tag scenario_case: "post.publish/stale-snapshot"
  test "rejects a stale public snapshot expectation without a partial publish" do
    fixture = fixture()
    {draft, _} = create(fixture)
    {public, _} = publish(fixture, draft, nil)
    {edited, _} = edit(fixture, draft, "Stale attempted revision")
    open_publish_window(fixture.actor)
    snapshots_before = snapshot_ids(edited["articleId"])

    {data, sample} = publish_request(fixture, edited, nil, expected_error: 4584)

    assert get_in(data, ["publishArticle"]) == nil
    assert sample.errorCodes == [4584]
    assert_public(fixture, public, length(snapshots_before))
    assert snapshot_ids(edited["articleId"]) == snapshots_before

    assert Repo.get!(ArticleWorkingCopy, edited["id"]).revision == edited["revision"]
    SqlCase.publish("post.publish/stale-snapshot", sample, @dimensions)
  end

  defp fixture do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = ArticleContentFixture.community(actor)
    conn = simu_conn(:user, actor) |> put_req_header("x-groupher-test-service-auth", "enabled")
    %{actor: actor, community: community, conn: conn}
  end

  defp create(fixture) do
    {data, sample} =
      SqlCase.request(fixture.conn, "CreateArticle", %{
        community: fixture.community.slug,
        thread: "POST",
        title: "Private draft",
        bodyBag: body("Private draft"),
        commandId: Ecto.UUID.generate()
      })

    assert %{"createArticle" => %{"articleId" => _} = draft} = data
    {draft, sample}
  end

  defp edit(fixture, draft, title) do
    {data, sample} =
      SqlCase.request(fixture.conn, "SaveWorkingCopy", %{
        articleId: draft["articleId"],
        workingCopyId: draft["id"],
        revision: draft["revision"],
        community: fixture.community.slug,
        title: title,
        bodyBag: body(title),
        commandId: Ecto.UUID.generate()
      })

    assert %{"saveWorkingCopy" => %{"title" => ^title} = edited} = data
    {edited, sample}
  end

  defp publish(fixture, draft, expected_snapshot) do
    {data, sample} = publish_request(fixture, draft, expected_snapshot)
    assert %{"publishArticle" => %{"snapshotId" => snapshot} = published} = data
    assert is_binary(snapshot)
    {published, sample}
  end

  defp publish_request(fixture, draft, expected_snapshot, opts \\ []) do
    variables = %{
      articleId: draft["articleId"],
      community: fixture.community.slug,
      source: %{workingCopyId: draft["id"], revision: draft["revision"]},
      expectedPublicSnapshotId: expected_snapshot,
      commandId: Ecto.UUID.generate()
    }

    SqlCase.request(
      fixture.conn,
      "PublishArticle",
      variables,
      Keyword.put(opts, :document, @publish_document)
    )
  end

  defp assert_public(fixture, published, count) do
    id = published["articleId"]
    title = published["title"]
    binding = Repo.get_by!(ArticleBinding, article_id: id, community_id: fixture.community.id)
    assert {:ok, %{title: ^title}} = read_article(fixture.community, :post, binding.inner_id)
    assert Repo.get_by!(ArticlePublic, article_id: id).snapshot_id == published["snapshotId"]
    assert snapshot_count(id) == count
  end

  defp snapshot_count(id) do
    Repo.aggregate(from(s in ArticleSnapshot, where: s.article_id == ^id), :count)
  end

  defp snapshot_ids(id) do
    Repo.all(from(s in ArticleSnapshot, where: s.article_id == ^id, select: s.id, order_by: s.id))
  end

  defp body(text) do
    mock_body_bag(mock_rich_text(text)) |> Map.update!(:thumbnail, &Jason.encode!/1)
  end

  defp open_publish_window(actor) do
    CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
      :last_publish_time,
      %User{id: actor.id},
      minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
    )
  end
end
