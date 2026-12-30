defmodule GroupherServer.TestWeb.DocAssetTest do
  use GroupherServer.TestMate, async: false

  import Plug.Conn

  @path "/api/docs/assets/asset_example"

  test "版本定位互斥，缺失、错配与未知字段均返回空响应" do
    id = Ecto.UUID.generate()
    params = %{community: "example", collectionId: id, articleId: id}

    for invalid <- [
          Map.delete(params, :community),
          Map.delete(params, :collectionId),
          Map.delete(params, :articleId),
          Map.put(params, :versionId, "bad"),
          Map.merge(params, %{workingCopyId: id, snapshotId: id}),
          Map.merge(params, %{versionId: id, snapshotId: id}),
          Map.put(params, :actorId, id)
        ] do
      denied(get(build_conn(), @path, invalid))
    end

    denied(get(build_conn(), @path <> "?" <> URI.encode_query(params) <> "&articleId=" <> id))
  end

  test "匿名用户不能读取指定草稿或历史版本" do
    {:ok, community} = db_insert(:community)
    {:ok, site} = GroupherServer.CMS.Docs.Collections.ensure_default(community)
    id = Ecto.UUID.generate()
    params = %{community: site.slug, collectionId: site.docs_collection_id, articleId: id}

    for key <- [:workingCopyId, :snapshotId, :versionId] do
      denied(get(build_conn(), @path, Map.put(params, key, id)))
    end
  end

  defp denied(conn) do
    assert response(conn, 404) == ""
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
  end
end
