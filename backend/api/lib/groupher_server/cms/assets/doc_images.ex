defmodule GroupherServer.CMS.Assets.DocImages do
  @moduledoc """
  仅服务端访问 Docs 私有图片。Provider 操作在事务外执行，读取后再次核对原始摘要。

      写入时先核对图片元数据 -> 上传私有对象
      读取时先获取私有对象 -> 核对元数据和摘要 -> 返回图片
  """

  alias GroupherServer.{CMS, Repo, ServiceAuth}
  alias CMS.Assets.Endpoints
  alias CMS.Import.Datasets

  @max_bytes 10 * 1024 * 1024
  @resource "https://assets.groupher.com/internal"

  @doc "识别允许的图片格式，完整解码由私有对象服务执行。"
  def metadata(bytes) when is_binary(bytes) and byte_size(bytes) in 1..@max_bytes do
    case mime(bytes) do
      nil ->
        {:error, :invalid_doc_image}

      mime ->
        {:ok, %{mime_type: mime, size_bytes: byte_size(bytes), digest: Datasets.digest(bytes)}}
    end
  end

  def metadata(_), do: {:error, :invalid_doc_image}

  defp mime(<<137, "PNG", 13, 10, 26, 10, _::binary>>), do: "image/png"
  defp mime(_), do: nil

  def put(resource, bytes) do
    with {:ok, metadata} <- metadata(bytes),
         true <- matches?(resource, metadata),
         {:ok, %{status: status}} when status in [200, 201, 204] <- request(:put, resource, bytes) do
      {:ok, :stored}
    else
      _ -> {:error, :doc_image_store_failed}
    end
  end

  def read(resource) do
    with {:ok, %{status: 200, body: bytes}} <- request(:get, resource, nil),
         {:ok, metadata} <- metadata(bytes),
         true <- matches?(resource, metadata) do
      {:ok, Map.put(metadata, :bytes, bytes)}
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end

  def delete(resource) do
    case request(:delete, resource, nil) do
      {:ok, %{status: status}} when status in [200, 204, 404] -> {:ok, :deleted}
      _ -> {:error, :doc_image_cleanup_failed}
    end
  end

  defp matches?(resource, metadata) do
    resource.digest == metadata.digest and resource.size_bytes == metadata.size_bytes and
      resource.mime_type == metadata.mime_type
  end

  defp request(method, resource, body) do
    with false <- Repo.in_transaction?(),
         {:ok, key} <- Ecto.UUID.cast(resource.object_key),
         {:ok, endpoint} <- Endpoints.fetch("ASSETS_HUB_DOCS_ENDPOINT"),
         {:ok, token} <- ServiceAuth.client_token(@resource, ["assets:docs:#{method}"]) do
      options =
        Application.fetch_env!(:groupher_server, :docs_import_http) |> Keyword.fetch!(:assets)

      Req.request(
        method: method,
        url: "#{endpoint}/internal/assets/docs-import/#{key}",
        headers: [
          {"authorization", "Bearer " <> token},
          {"content-type", resource.mime_type},
          {"x-content-sha256", resource.digest}
        ],
        body: body,
        decode_body: false,
        redirect: false,
        retry: false,
        receive_timeout: Keyword.fetch!(options, :receive_timeout),
        connect_options: Keyword.fetch!(options, :connect_options),
        plug: Application.get_env(:groupher_server, __MODULE__, [])[:plug]
      )
    else
      _ -> {:error, :doc_image_unavailable}
    end
  end
end
