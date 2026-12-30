defmodule GroupherServerWeb.Controller.DocAsset do
  @moduledoc """
  按社区、集合、文章和版本读取文档图片。匿名请求也要通过版本授权。
  缺失、无权或身份不匹配时返回空的 404，所有响应禁止缓存。

      图片请求 -> DocAsset.show -> CMS.docs_collection_target -> CMS.read_doc_image
  """

  use GroupherServerWeb, :controller

  alias GroupherServer.{CMS, FrontDesk}

  @versions %{
    "workingCopyId" => :working_copy,
    "snapshotId" => :snapshot,
    "versionId" => :version
  }

  def show(conn, _) do
    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("cross-origin-resource-policy", "same-origin")

    ref = conn.path_params["assetPublicRef"]

    with {:ok, actor} <- reader(conn),
         {:ok, slug, collection_id, article_id, version} <- locator(conn),
         {:ok, community} <- FrontDesk.resolve_community(slug, actor, []),
         {:ok, site} <- CMS.docs_collection_target(community, collection_id),
         {:ok, image} <- CMS.read_doc_image(site, actor, article_id, version, ref) do
      conn |> put_resp_content_type(image.mime_type, nil) |> send_resp(200, image.bytes)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  defp reader(conn) do
    case get_in(conn.private, [:absinthe, :context]) do
      %{browser_session_user: user} -> {:ok, user}
      %{auth_failure: _} -> {:error, :doc_image_unavailable}
      %{service_actor: _} -> {:error, :doc_image_unavailable}
      %{cur_user: _} -> {:error, :doc_image_unavailable}
      _ -> {:ok, nil}
    end
  end

  defp locator(conn) do
    params = conn.query_params

    with true <- length(String.split(conn.query_string, "&")) == map_size(params),
         %{"community" => slug, "collectionId" => collection, "articleId" => article} <- params,
         true <- is_binary(slug) and slug != "",
         {:ok, collection_id} <- uuid(collection),
         {:ok, article_id} <- uuid(article),
         {:ok, version} <- version(Map.drop(params, ["community", "collectionId", "articleId"])) do
      {:ok, slug, collection_id, article_id, version}
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end

  defp version(params) when map_size(params) == 0, do: {:ok, :public}

  defp version(params) when map_size(params) == 1 do
    [{key, raw}] = Map.to_list(params)

    with {:ok, kind} <- Map.fetch(@versions, key),
         {:ok, id} <- uuid(raw) do
      {:ok, {kind, id}}
    end
  end

  defp version(_), do: {:error, :doc_image_unavailable}

  defp uuid(raw) when is_binary(raw) and byte_size(raw) == 36, do: Ecto.UUID.cast(raw)
  defp uuid(_), do: :error
end
