defmodule GroupherServerWeb.DocExportWorker do
  @moduledoc """
  在数据库事务外将冻结文件交给 Import Worker 打包。
  限制文件总量、编码后的请求大小及 ZIP 响应大小，禁止重定向和自动重试。

      DocExport.download -> DocExportWorker.pack -> Import Worker /internal/import/export
  """

  alias GroupherServer.{CMS, Repo, ServiceAuth}
  alias CMS.Import.Dispatch

  @resource "https://import.groupher.com/internal/import/dispatch"
  @max_files 100 * 1024 * 1024
  @max_request 140 * 1024 * 1024
  @max_zip 50 * 1024 * 1024

  def pack(%{format: format, files: files, losses: losses})
      when format in ["native", "markdown"] and is_map(files) do
    config = Application.get_env(:groupher_server, Dispatch, [])
    origin = config[:origin]

    with false <- Repo.in_transaction?(),
         true <- is_binary(origin) and origin != "",
         {:ok, encoded} <- encode_files(files),
         body = Jason.encode_to_iodata!(%{format: format, files: encoded, losses: losses}),
         true <- IO.iodata_length(body) <= @max_request,
         {:ok, token} <- ServiceAuth.client_token(@resource, ["import:dispatch"]),
         {:ok, %{status: 200} = response} <-
           Req.post(String.trim_trailing(origin, "/") <> "/internal/import/export",
             body: body,
             headers: [
               {"authorization", "Bearer " <> token},
               {"content-type", "application/json"},
               {"accept", "application/zip"}
             ],
             redirect: false,
             retry: false,
             decode_body: false,
             compressed: false,
             receive_timeout: 30_000,
             plug: config[:plug],
             into: &collect/2
           ),
         ["application/zip"] <- Req.Response.get_header(response, "content-type"),
         {size, chunks} when size in 1..@max_zip <- Req.Response.get_private(response, :zip),
         <<"PK", 3, 4, _::binary>> = zip <- IO.iodata_to_binary(Enum.reverse(chunks)),
         true <- complete?(zip) do
      {:ok, zip}
    else
      _ -> {:error, :export_unavailable}
    end
  end

  defp encode_files(files) do
    size = Enum.reduce(files, 0, fn {_, bytes}, sum -> sum + byte_size(bytes) end)

    if size in 1..@max_files do
      encoded =
        for {path, bytes} <- Enum.sort(files), do: %{path: path, base64: Base.encode64(bytes)}

      {:ok, encoded}
    else
      {:error, :export_unavailable}
    end
  end

  defp collect({:data, chunk}, {request, response}) do
    {size, chunks} = Req.Response.get_private(response, :zip, {0, []})
    total = size + byte_size(chunk)

    if total <= @max_zip do
      {:cont, {request, Req.Response.put_private(response, :zip, {total, [chunk | chunks]})}}
    else
      {:halt, {request, Req.Response.put_private(response, :zip, :overflow)}}
    end
  end

  # Worker 输出无 ZIP 注释，尾部目录必须完整且准确落在结束记录前。
  defp complete?(zip) when byte_size(zip) >= 22 do
    offset = byte_size(zip) - 22

    case binary_part(zip, offset, 22) do
      <<"PK", 5, 6, 0::32, count::little-16, count::little-16, size::little-32, start::little-32,
        0::16>> ->
        count > 0 and size > 0 and start + size == offset

      _ ->
        false
    end
  end

  defp complete?(_), do: false
end
