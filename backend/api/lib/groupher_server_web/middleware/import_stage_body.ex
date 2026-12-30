defmodule GroupherServerWeb.Middleware.ImportStageBody do
  @moduledoc """
  在通用解析器前按实际字节读取导入暂存和导出请求。
  暂存上限为 6 MiB，导出上限为 64 KiB。两者均拒绝重复 JSON 键。
  暂存请求额外记录原始字节数，其他请求沿用默认解析配置。

      POST /internal/import/stage -> ImportStageBody -> Import.stage
      POST /api/docs/export/prepare 或 download -> ImportStageBody -> DocExport
  """

  import Plug.Conn
  alias GroupherServer.CMS

  @limit 6 * 1024 * 1024

  def init(opts), do: opts

  def call(%{method: "POST", path_info: ["internal", "import", "stage"]} = conn, _) do
    with ["application/json" <> _] <- get_req_header(conn, "content-type"),
         {:ok, bytes, conn} <- read_body(conn, length: @limit + 1),
         true <- byte_size(bytes) in 1..@limit,
         {:ok, body} when is_map(body) <- CMS.decode_doc_import_json(bytes, "stage") do
      %{conn | body_params: body}
      |> assign(:import_request_bytes, byte_size(bytes))
    else
      {:more, _, conn} -> invalid(conn)
      _ -> invalid(conn)
    end
  end

  def call(%{method: "POST", path_info: ["api", "docs", "export", action]} = conn, _)
      when action in ["prepare", "download"] do
    limit = 64 * 1024

    with "" <- conn.query_string,
         [type] <- get_req_header(conn, "content-type"),
         "application/json" <- type |> String.split(";", parts: 2) |> hd(),
         {:ok, bytes, conn} <- read_body(conn, length: limit + 1),
         true <- byte_size(bytes) in 1..limit,
         {:ok, body} when is_map(body) <- CMS.decode_doc_import_json(bytes, "export") do
      %{conn | body_params: body}
    else
      {:more, _, conn} -> invalid(conn)
      _ -> invalid(conn)
    end
  end

  def call(conn, _), do: conn

  defp invalid(conn) do
    cache =
      if match?(["api", "docs", "export" | _], conn.path_info),
        do: "private, no-store",
        else: "no-store"

    conn
    |> put_resp_header("cache-control", cache)
    |> put_resp_content_type("application/json")
    |> send_resp(400, Jason.encode!(%{errorCode: "import_input_invalid", retryable: false}))
    |> halt()
  end
end
