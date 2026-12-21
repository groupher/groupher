Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostLifecycleTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias CMS.Model.{
    ArticleAssetRef,
    ArticleSnapshot,
    ArticleWorkingCopy,
    CommunityAsset,
    TrashedArticle
  }

  alias GroupherServer.Performance
  alias Performance.SqlCase
  alias Test.ArticleContentFixture

  @moduletag :performance

  @tag scenario_case: "post.publish/direct-first"
  test "captures direct Post publishing and verifies its public snapshot" do
    fixture = publish_fixture()
    verify_publish(fixture, "post.publish/direct-first")
  end

  @tag scenario_case: "post.publish/direct-replay"
  test "replays direct publishing without creating a second snapshot" do
    fixture = publish_fixture()
    {data, _} = SqlCase.request(fixture.conn, "CreateAndPublishArticle", fixture.variables)
    assert %{"createAndPublishArticle" => first} = data
    assert verify_publish(fixture, "post.publish/direct-replay") == first
  end

  @tag scenario_case: "post.emotion/first"
  test "captures Post emotion and reads the reaction as a guest" do
    {community, post, _, actor} = mock_article(:post)
    path = api_path(community, post)

    {data, sample} =
      SqlCase.request(simu_conn(:user, actor), "EmotionToPost", %{
        article: path,
        emotion: "BEER",
        commandId: Ecto.UUID.generate()
      })

    assert sample.status == "collected"
    assert get_in(data, ["emotionToPost", "interactionState", "viewerEmotion"]) == "BEER"
    assert {:ok, _} = CMS.Outbox.InteractionDispatcher.dispatch()
    assert {:ok, _} = CMS.Interactions.Projection.AsyncStats.run()
    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()
    assert {:ok, public} = read_article(community, :post, path.innerId)

    assert Enum.any?(
             CMS.Interactions.counts([public])[{:post, post.id}].emotion_counts,
             fn row -> row.type == :beer and row.count == 1 end
           )

    SqlCase.publish("post.emotion/first", sample, %{identity: "owner", size: 1})
  end

  @tag scenario_case: "post.trash/first"
  test "captures trash and checks the article is hidden but retained" do
    {community, post, _, actor} = mock_article(:post)
    {trashed, sample} = trash(community, post, simu_conn(:user, actor))
    expected_inner_id = api_path(community, post).innerId
    assert get_in(trashed, ["article", "innerId"]) == expected_inner_id
    assert Repo.get(Article, post.id)
    assert {:error, _} = read_article(community, :post, expected_inner_id)
    SqlCase.publish("post.trash/first", sample, %{identity: "owner", size: 0})
  end

  @tag scenario_case: "post.restore/first"
  test "captures restoration and reads the same public post" do
    {community, post, _, actor} = mock_article(:post)
    conn = simu_conn(:user, actor)
    {trashed, _} = trash(community, post, conn)
    variables = trash_variables(community, trashed)
    {data, sample} = SqlCase.request(conn, "restoreTrashedPost", variables)
    expected_inner_id = api_path(community, post).innerId
    assert sample.status == "collected"
    assert get_in(data, ["restoreTrashedArticle", "innerId"]) == expected_inner_id
    assert {:ok, %{id: id}} = read_article(community, :post, expected_inner_id)
    assert id == post.id
    SqlCase.publish("post.restore/first", sample, %{identity: "owner", size: 0})
  end

  @tag scenario_case: "post.restore/stale-entry"
  test "rejects restoring a stale entry after the same Post is trashed again" do
    {community, post, _, actor} = mock_article(:post)
    conn = trash_manager(community, actor)
    {first, _} = trash(community, post, conn)
    restore = trash_variables(community, first)
    {restored, _} = SqlCase.request(conn, "restoreTrashedPost", restore)
    inner_id = api_path(community, post).innerId
    assert get_in(restored, ["restoreTrashedArticle", "innerId"]) == inner_id

    {second, _} = trash(community, post, conn)
    assert second["id"] != first["id"]

    {data, sample} =
      SqlCase.request(conn, "restoreTrashedPost", trash_variables(community, first),
        expected_error: 6011
      )

    assert get_in(data, ["restoreTrashedArticle"]) == nil
    assert sample.errorCodes == [6011]
    assert {:error, _} = read_article(community, :post, inner_id)

    assert %TrashedArticle{hash_id: current_entry} =
             Repo.get_by(TrashedArticle, article_id: post.id)

    assert current_entry == second["id"]

    SqlCase.publish("post.restore/stale-entry", sample, %{
      identity: "owner-with-trash-grant",
      size: 0
    })
  end

  @tag scenario_case: "post.permanent-delete/first"
  test "captures permanent deletion in the sandbox at two comment counts" do
    for size <- [0, 20] do
      {community, post, _, actor} = mock_article(:post)
      path = api_path(community, post)

      for _ <- List.duplicate(:comment, size) do
        assert {:ok, _} =
                 CMS.Comments.create_comment(
                   community,
                   :post,
                   path.innerId,
                   mock_comment(),
                   actor,
                   Ecto.UUID.generate()
                 )
      end

      conn = trash_manager(community, actor)

      {trashed, _} = trash(community, post, conn)

      {data, sample} =
        SqlCase.request(conn, "permanentlyDeleteTrashedPost", trash_variables(community, trashed))

      assert sample.status == "collected"
      assert get_in(data, ["permanentlyDeleteTrashedArticle", "done"]) == true
      assert {:error, _} = read_article(community, :post, path.innerId)
      refute Repo.get(Article, post.id)
      refute Repo.exists?(from(c in Comment, where: c.article_id == ^post.id))

      SqlCase.publish("post.permanent-delete/first", sample, %{
        identity: "owner-with-trash-grant",
        size: size
      })
    end
  end

  @tag scenario_case: "post.permanent-delete/asset-scope"
  test "removes only the target Post's working copy and snapshot attachment references" do
    for size <- [1, 20] do
      {community, post, _, actor} = mock_article(:post)
      {:ok, second_author} = db_insert(:user)
      {_, survivor, _, _} = mock_article(:post, community, second_author)

      {:ok, asset} =
        CMS.Assets.register_to_community(
          community,
          %{
            asset_type: :image,
            filename: "shared.png",
            mime_type: "image/png",
            url: "https://assets.groupher.test/shared.png",
            size_bytes: 1_000,
            width: 640,
            height: 360
          },
          actor,
          Ecto.UUID.generate()
        )

      target_refs = attachment_refs(community, post, asset, size)
      survivor_refs = attachment_refs(community, survivor, asset, 1)
      conn = trash_manager(community, actor)
      {trashed, _} = trash(community, post, conn)
      assert asset_ref_ids(asset) == Enum.sort(target_refs ++ survivor_refs)

      {data, sample} =
        SqlCase.request(conn, "permanentlyDeleteTrashedPost", trash_variables(community, trashed))

      assert sample.status == "collected"
      assert get_in(data, ["permanentlyDeleteTrashedArticle", "done"]) == true
      refute Repo.get(Article, post.id)
      assert Repo.get(CommunityAsset, asset.id)
      assert asset_ref_ids(asset) == Enum.sort(survivor_refs)

      assert {:ok, %{id: id}} =
               read_article(community, :post, article_inner_id(survivor, community))

      assert id == survivor.id

      SqlCase.publish("post.permanent-delete/asset-scope", sample, %{
        identity: "owner-with-trash-grant",
        size: size
      })
    end
  end

  defp attachment_refs(community, post, asset, size) do
    working_copy = Repo.get_by!(ArticleWorkingCopy, article_id: post.id, scope_type: :default)
    snapshot = Repo.get_by!(ArticleSnapshot, article_id: post.id)

    for owner <- [%{working_copy_id: working_copy.id}, %{snapshot_id: snapshot.id}],
        position <- 1..size do
      attrs =
        Map.merge(owner, %{
          community_id: community.id,
          asset_id: asset.id,
          block_id: "attachment-#{position}",
          usage: :attachment,
          position: position
        })

      ref = %ArticleAssetRef{} |> ArticleAssetRef.changeset(attrs) |> Repo.insert!()
      ref.id
    end
  end

  defp asset_ref_ids(asset) do
    Repo.all(
      from(ref in ArticleAssetRef,
        where: ref.asset_id == ^asset.id,
        select: ref.id,
        order_by: ref.id
      )
    )
  end

  defp trash_manager(community, actor) do
    simu_conn(:user, actor,
      passport: %{
        global: %{is_root: false, permissions: %{}},
        communities: %{
          community.slug => %{
            permissions: %{
              "community.article.hide" => true,
              "community.article.trash.read" => true
            }
          }
        },
        community_permissions: %{}
      }
    )
  end

  defp publish_fixture do
    {:ok, actor} = db_insert(:user)
    {:ok, community} = ArticleContentFixture.community(actor)

    body =
      mock_body_bag(mock_rich_text("Scenario publish body"))
      |> Map.update!(:thumbnail, &Jason.encode!/1)

    conn = simu_conn(:user, actor) |> put_req_header("x-groupher-test-service-auth", "enabled")

    %{
      conn: conn,
      community: community,
      variables: %{
        community: community.slug,
        thread: "POST",
        title: "Scenario publish",
        bodyBag: body,
        commandId: Ecto.UUID.generate()
      }
    }
  end

  defp verify_publish(fixture, key) do
    {data, sample} = SqlCase.request(fixture.conn, "CreateAndPublishArticle", fixture.variables)
    assert sample.status == "collected"
    assert %{"createAndPublishArticle" => published} = data
    id = published["articleId"]
    binding = Repo.get_by!(ArticleBinding, article_id: id, community_id: fixture.community.id)

    assert {:ok, %{title: "Scenario publish"}} =
             read_article(fixture.community, :post, binding.inner_id)

    assert 1 ==
             Repo.aggregate(
               from(s in CMS.Model.ArticleSnapshot, where: s.article_id == ^id),
               :count
             )

    SqlCase.publish(key, sample, %{identity: "owner-service", size: 1})
    published
  end

  defp trash(community, post, conn) do
    document = String.replace(S.Article.m(:trash_article), "mutation(", "mutation TrashArticle(")
    variables = %{article: api_path(community, post), commandId: Ecto.UUID.generate()}
    {data, sample} = SqlCase.request(conn, "TrashArticle", variables, document: document)
    assert sample.status == "collected"
    assert %{"trashArticle" => trashed} = data
    {trashed, sample}
  end

  defp trash_variables(community, trashed) do
    %{
      id: trashed["id"],
      community: community.slug,
      thread: "POST",
      commandId: Ecto.UUID.generate()
    }
  end

  defp api_path(community, post) do
    %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }
  end
end
