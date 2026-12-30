defmodule GroupherServer.Test.CMS.Assets.DocImagesTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Assets.{DocImages, Persist}
  alias CMS.Import.DocAssets
  alias CMS.Import.DocAssets.Resource
  alias CMS.Import.Model.{Connection, Job}
  alias CMS.Model.{ArticleAssetRef, ArticlePublic, CommunityAsset}

  @cache :groupher_service_token_cache
  @endpoint "ASSETS_HUB_DOCS_ENDPOINT"
  @png <<137, "PNG", 13, 10, 26, 10, 1, 2, 3>>

  test "只识别受支持的二进制图片并按原始字节计算摘要" do
    png = <<137, "PNG", 13, 10, 26, 10, 1, 2, 3>>
    digest = :crypto.hash(:sha256, png) |> Base.encode16(case: :lower)

    assert {:ok, %{mime_type: "image/png", digest: ^digest, size_bytes: 11}} =
             DocImages.metadata(png)

    assert {:error, :invalid_doc_image} = DocImages.metadata("<svg/>")
    assert {:error, :invalid_doc_image} = DocImages.metadata("https://example.org/image.png")
    assert {:error, :invalid_doc_image} = DocImages.metadata(<<>>)
  end

  test "通用登记无法占用 Docs 私有存储身份" do
    {:ok, community} = mock_community()

    assert {:error, _} =
             Persist.register(community, %{
               storage: "docs-private",
               storage_key: Ecto.UUID.generate(),
               url: "https://example.org/image.png",
               size_bytes: 1
             })
  end

  test "Widget 和普通资产不能转为受保护的 Docs 图片" do
    article_id = Ecto.UUID.generate()

    for attrs <- [
          %{storage: "r2", requires_reader_access: true},
          %{storage: "docs-private", requires_reader_access: false},
          %{storage: "docs-private", requires_reader_access: true, thread: :post}
        ] do
      asset = struct!(CommunityAsset, Map.merge(%{thread: :doc, asset_type: :image}, attrs))

      assert {:error, :doc_image_unavailable} =
               DocAssets.authorize_ref(asset, %{article_id: article_id})
    end
  end

  test "缺失草稿或历史授权时不能回退至公开头" do
    {site, doc, _, _} = mock_article(:doc)
    ref = "asset_" <> Ecto.UUID.generate()

    for version <- [{:working_copy, Ecto.UUID.generate()}, {:snapshot, doc.snapshot_id}] do
      assert {:error, :doc_image_unavailable} = DocAssets.read(site, nil, doc.id, version, ref)
    end
  end

  test "仍可重试的失败任务保留原图和稳定引用直至过期" do
    {site, _, _, actor} = mock_article(:doc)
    resource = resource(site, actor, :failed)
    job = Repo.get!(Job, resource.job_id)

    job =
      Repo.update!(
        Ecto.Changeset.change(job,
          retryable: true,
          expires_at: DateTime.add(DateTime.utc_now(:second), 600)
        )
      )

    assert {:error, :import_job_not_ready} = DocAssets.cleanup(job)
    assert Repo.get!(Resource, resource.id).public_ref == resource.public_ref
  end

  test "过期上传保留失败的清理意图，重试删除同一个对象" do
    with_provider("delete")
    {site, _, _, actor} = mock_article(:doc)
    resource = resource(site, actor, :expired)

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "DELETE"
      assert conn.request_path == "/internal/assets/docs-import/#{resource.object_key}"
      Plug.Conn.send_resp(conn, 503, "")
    end)

    assert {:ok, %{failed: 1}} = DocAssets.cleanup_expired()
    assert Repo.get!(Resource, resource.id).status == :discarded

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/internal/assets/docs-import/#{resource.object_key}"
      Plug.Conn.send_resp(conn, 204, "")
    end)

    assert {:ok, %{failed: 0}} = DocAssets.cleanup_expired()
    refute Repo.get(Resource, resource.id)
  end

  test "对象读取期间公开头被撤下时拒绝返回已取回的图片" do
    with_provider("get")
    {site, doc, _, actor} = mock_article(:doc)
    resource = resource(site, actor, :completed)

    asset =
      %CommunityAsset{}
      |> CommunityAsset.changeset(%{
        community_id: site.id,
        public_ref: resource.public_ref,
        url: "/api/docs/assets/" <> resource.public_ref,
        size_bytes: resource.size_bytes,
        content_hash: resource.digest,
        mime_type: resource.mime_type,
        storage: "docs-private",
        storage_key: resource.object_key,
        thread: :doc,
        asset_type: :image
      })
      |> Ecto.Changeset.put_change(:requires_reader_access, true)
      |> Repo.insert!()

    Repo.update!(
      Ecto.Changeset.change(resource, status: :bound, article_id: doc.id, asset_id: asset.id)
    )

    Repo.insert!(%ArticleAssetRef{
      community_id: site.id,
      asset_id: asset.id,
      snapshot_id: doc.snapshot_id,
      block_type: "img",
      usage: :inline,
      source: "plate",
      position: 0
    })

    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.method == "GET"
      Repo.delete!(Repo.get!(ArticlePublic, doc.id))
      Plug.Conn.send_resp(conn, 200, @png)
    end)

    assert {:error, :doc_image_unavailable} =
             DocAssets.read(site, nil, doc.id, :public, resource.public_ref)

    refute Repo.get(ArticlePublic, doc.id)
  end

  defp resource(site, actor, status) do
    connection =
      Repo.insert!(%Connection{
        community_id: site.id,
        platform: :archive,
        source_ref: Ecto.UUID.generate()
      })

    job =
      Repo.insert!(%Job{
        community_id: site.id,
        actor_id: actor.id,
        connection_id: connection.id,
        command_id: Ecto.UUID.generate(),
        source_info: %{"platform" => "archive"},
        expires_at: DateTime.add(DateTime.utc_now(:second), -60),
        plan_revision: 1,
        status: status
      })

    {:ok, metadata} = DocImages.metadata(@png)

    Repo.insert!(
      struct!(
        Resource,
        Map.merge(metadata, %{
          job_id: job.id,
          community_id: site.id,
          actor_id: actor.id,
          plan_revision: 1,
          target_key: "desktop",
          content_key: "guide",
          asset_key: "diagram",
          object_key: Ecto.UUID.generate(),
          public_ref: "asset_" <> Ecto.UUID.generate(),
          status: :staged,
          expires_at: job.expires_at
        })
      )
    )
  end

  defp with_provider(operation) do
    key = {"https://assets.groupher.com/internal", ["assets:docs:#{operation}"]}
    previous = Application.get_env(:groupher_server, DocImages)
    endpoint = System.get_env(@endpoint)
    tokens = :ets.lookup(@cache, key)
    :ets.insert(@cache, {key, "test-token", System.system_time(:second) + 600})
    System.put_env(@endpoint, "https://assets.example")
    Application.put_env(:groupher_server, DocImages, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      :ets.delete(@cache, key)
      :ets.insert(@cache, tokens)
      if endpoint, do: System.put_env(@endpoint, endpoint), else: System.delete_env(@endpoint)

      if previous do
        Application.put_env(:groupher_server, DocImages, previous)
      else
        Application.delete_env(:groupher_server, DocImages)
      end
    end)
  end
end
