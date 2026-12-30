defmodule GroupherServer.CMS.Import.PackageFiles do
  @moduledoc """
  按当前分析实例逐文件读取受权归档，限制单文件和展开总量。

      分析实例 -> 服务鉴权与校验清单摘要 -> 按路径限量读取原始文件
  """

  alias GroupherServer.{CMS, Repo, ServiceAuth}
  alias CMS.Import.{Datasets, Dispatch}
  alias CMS.Import.NativePackage.{JSON, Manifest}

  @max_file 10 * 1024 * 1024
  @max_total 100 * 1024 * 1024
  @resource "https://import.groupher.com/internal/import/dispatch"

  def read(input, digest) do
    config = Application.get_env(:groupher_server, Dispatch, [])
    origin = Keyword.get(config, :origin)

    with false <- Repo.in_transaction?(),
         true <- is_binary(origin) and origin != "",
         {:ok, token} <- ServiceAuth.client_token(@resource, ["import:dispatch"]),
         {:ok, bytes} <- fetch(config, token, input, "manifest.json"),
         true <- Datasets.digest(bytes) == digest,
         {:ok, raw} <- JSON.decode(bytes, "manifest.json"),
         {:ok, manifest} <- Manifest.validate(raw),
         paths = Enum.map(manifest["contents"] ++ manifest["assets"], & &1["path"]),
         true <- length(paths) < 5000 and length(paths) == length(Enum.uniq(paths)),
         false <- "manifest.json" in paths do
      collect(config, token, input, paths, bytes)
    else
      {:error, :import_dispatch_unavailable} = error -> error
      _ -> {:error, :import_proof_invalid}
    end
  end

  defp collect(config, token, input, paths, manifest) do
    initial = {%{"manifest.json" => manifest}, byte_size(manifest)}

    Enum.reduce_while(paths, {:ok, initial}, fn path, {:ok, {files, size}} ->
      case fetch(config, token, input, path) do
        {:ok, bytes} when size + byte_size(bytes) <= @max_total ->
          {:cont, {:ok, {Map.put(files, path, bytes), size + byte_size(bytes)}}}

        {:ok, _} ->
          {:halt, {:error, :import_input_invalid}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, {files, _}} -> {:ok, files}
      error -> error
    end
  end

  defp fetch(config, token, input, path) do
    origin = String.trim_trailing(config[:origin], "/")

    body = %{
      jobId: input.job_id,
      phase: input.phase,
      attempt: input.attempt,
      instanceId: input.instance_id,
      path: path
    }

    case Req.post(origin <> "/internal/import/package-file",
           json: body,
           headers: [{"authorization", "Bearer " <> token}],
           redirect: false,
           retry: false,
           decode_body: false,
           receive_timeout: 5_000,
           plug: config[:plug]
         ) do
      {:ok, %{status: 200, body: bytes}}
      when is_binary(bytes) and byte_size(bytes) <= @max_file ->
        {:ok, bytes}

      {:ok, %{status: 200}} ->
        {:error, :import_input_invalid}

      {:ok, %{status: status}} when status in 400..499 ->
        {:error, :import_proof_invalid}

      _ ->
        {:error, :import_dispatch_unavailable}
    end
  end
end
