defmodule GroupherServerWeb.RequestLogger do
  @moduledoc """
  在 HTTP 入口生成可信请求 ID，供响应头、访问日志和 GraphQL context 共用。

      Endpoint -> RequestLogger -> Plug.Logger -> Context
  """
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    Logger.reset_metadata()

    conn
    |> Plug.Conn.delete_req_header("x-request-id")
    |> Plug.RequestId.call(
      Plug.RequestId.init(
        assign_as: :http_request_id,
        logger_metadata_key: :http_request_id
      )
    )
  end

  @doc "Logs an MCP correlation ID after service authentication succeeds."
  def bind_verified_mcp(conn) do
    with [id] <- Plug.Conn.get_req_header(conn, "x-groupher-mcp-request-id"),
         {:ok, ^id} <- Ecto.UUID.cast(id),
         true <- byte_size(id) == 36 do
      Logger.metadata(mcp_request_id: id)
    end
  end
end
