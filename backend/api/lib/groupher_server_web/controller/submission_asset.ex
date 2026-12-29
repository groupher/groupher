defmodule GroupherServerWeb.Controller.SubmissionAsset do
  @moduledoc """
  交付标注截图和普通附件前，按当前读者验证发言、引用和资产状态。

  文件请求 -> Discussion 校验读权 -> Assets Hub 交付字节
  """
  use GroupherServerWeb, :controller
  alias GroupherServer.CMS

  def show(conn, _params) do
    params = conn.path_params

    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")

    reader = get_in(conn.private, [:absinthe, :context, :browser_session_user])

    with {:ok, root} <- Ecto.UUID.cast(params["root"]),
         {community, ""} when community > 0 and community <= 9_223_372_036_854_775_807 <-
           Integer.parse(params["community"]),
         {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <-
           Integer.parse(params["annotation"]),
         {:ok, asset, url, mime} <- resolve(params, root, community, reader, id),
         {:ok, bytes} <- read_bytes(asset, url, mime) do
      conn =
        if params["owner"],
          do:
            put_resp_header(
              conn,
              "content-disposition",
              "attachment; filename*=UTF-8''" <>
                URI.encode(asset.filename, &URI.char_unreserved?/1)
            ),
          else: conn

      conn |> put_resp_content_type(mime, nil) |> send_resp(200, bytes)
    else
      _ -> send_resp(conn, 404, "")
    end
  end

  def locator_image(conn, root, community, reader, row) do
    with {:ok, asset, url, mime} <-
           resolve(%{"variant" => "original"}, root, community, reader, row),
         {:ok, bytes} <- read_bytes(asset, url, mime) do
      conn
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type(mime, nil)
      |> send_resp(200, bytes)
      |> halt()
    else
      _ -> send_resp(conn, 404, "") |> halt()
    end
  end

  defp read_bytes(asset, url, mime) do
    with true <- asset.storage == "r2" and asset.size_bytes in 1..10_485_760,
         {:ok, %{status: 200, body: bytes, headers: headers}} <-
           Req.get(url,
             redirect: false,
             retry: false,
             decode_body: false,
             receive_timeout: 10_000
           ),
         true <-
           headers["content-type"] == [mime] and byte_size(bytes) == asset.size_bytes do
      {:ok, bytes}
    else
      _ -> {:error, :not_found}
    end
  end

  defp resolve(%{"owner" => owner}, root, community, reader, id)
       when owner in ["post", "comment"] do
    with {:ok, asset} <- CMS.submission_attachment(root, community, reader, owner, id) do
      {:ok, asset, CMS.asset_attachment_read_url(asset), "application/octet-stream"}
    end
  end

  defp resolve(%{"variant" => variant}, root, community, reader, id)
       when variant in ["original", "thumbnail"] do
    with {:ok, asset} <-
           CMS.annotation_image(
             root,
             community,
             reader,
             id,
             String.to_existing_atom(variant)
           ),
         true <- asset.mime_type in ~w(image/png image/jpeg image/webp image/avif image/gif) do
      {:ok, asset, CMS.asset_image_read_url(asset, asset.content_hash || asset.url_hash, 30),
       asset.mime_type}
    end
  end

  defp resolve(_, _, _, _, _), do: {:error, :not_found}
end
