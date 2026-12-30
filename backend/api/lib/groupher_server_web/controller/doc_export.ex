defmodule GroupherServerWeb.Controller.DocExport do
  @moduledoc """
  登录用户先预览导出范围和损失，再凭短期令牌下载 ZIP。
  两个入口均校验浏览器请求。打包完成后再次核验冻结选择和当前权限。

      prepare -> CMS.prepare_doc_export -> 预览与下载令牌
      download -> CMS.doc_export_package -> DocExportWorker.pack -> CMS.authorize_doc_export_download
  """

  use GroupherServerWeb, :controller

  alias GroupherServer.{CMS, FrontDesk}
  alias GroupherServerWeb.{Context, DocExportWorker, Middleware.BrowserCsrf}

  @errors %{
    import_input_invalid: 400,
    export_forbidden: 403,
    export_stale: 409,
    export_blocked: 409,
    export_expired: 410,
    export_unavailable: 503
  }

  def prepare(conn, _) do
    conn = private_response(conn)

    with {:ok, slug, input} <- request(conn),
         {:ok, selection} <- selection(input),
         {:ok, community, actor} <- authorize(conn, slug),
         {:ok, preview} <- CMS.prepare_doc_export(community, actor, selection) do
      json(conn, %{
        token: preview.token,
        expiresAt: preview.expires_at,
        scope: preview.scope,
        format: preview.format,
        collectionCount: preview.collection_count,
        pageCount: preview.page_count,
        contentCount: preview.content_count,
        assetCount: preview.asset_count,
        dependencies: preview.dependencies,
        blockers: preview.blockers,
        losses: preview.losses
      })
    else
      {:error, reason} -> reject(conn, reason)
    end
  end

  def download(conn, _) do
    conn = private_response(conn)

    with {:ok, slug, input} <- request(conn),
         %{"token" => token} when map_size(input) == 1 and is_binary(token) and token != "" <-
           input,
         {:ok, community, actor} <- authorize(conn, slug),
         {:ok, package} <- CMS.doc_export_package(community, actor, token),
         {:ok, archive} <- DocExportWorker.pack(package),
         {:ok, :pass} <- CMS.authorize_doc_export_download(community, actor, token) do
      conn
      |> put_resp_content_type("application/zip", nil)
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="docs-#{package.format}.zip")
      )
      |> send_resp(200, archive)
    else
      {:error, reason} -> reject(conn, reason)
      _ -> reject(conn, :import_input_invalid)
    end
  end

  defp request(%{body_params: %{"community" => slug} = body})
       when is_binary(slug) and slug != "" do
    {:ok, slug, Map.delete(body, "community")}
  end

  defp request(_), do: {:error, :import_input_invalid}

  defp authorize(conn, slug) do
    with true <- verified_request?(conn),
         {:ok, actor} <- Context.authenticate_browser_session(conn),
         {:ok, community} <- FrontDesk.resolve_community(slug, actor, []) do
      {:ok, community, actor}
    else
      _ -> {:error, :export_forbidden}
    end
  end

  defp verified_request?(conn) do
    get_req_header(conn, "authorization") == [] and
      get_req_header(conn, "x-groupher-user-authorization") == [] and
      get_req_header(conn, "x-groupher-csrf") == ["1"] and
      (get_req_header(conn, "origin") == [] or BrowserCsrf.verified_post?(conn))
  end

  defp selection(
         %{
           "collectionIds" => ids,
           "scope" => scope,
           "format" => format,
           "excludeExternal" => exclude
         } = input
       )
       when map_size(input) == 4 and is_list(ids) and length(ids) in 1..300 do
    if Enum.all?(ids, &(is_binary(&1) and byte_size(&1) == 36)) do
      {:ok, %{collection_ids: ids, scope: scope, format: format, exclude_external: exclude}}
    else
      {:error, :import_input_invalid}
    end
  end

  defp selection(_), do: {:error, :import_input_invalid}

  defp private_response(conn) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("x-content-type-options", "nosniff")
  end

  defp reject(conn, reason) do
    code = if Map.has_key?(@errors, reason), do: reason, else: :export_unavailable
    conn |> put_status(Map.fetch!(@errors, code)) |> json(%{errorCode: code, retryable: false})
  end
end
