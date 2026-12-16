defmodule GroupherServerWeb.GraphQL.BatchGuard do
  @moduledoc """
  在普通执行入口拒绝 HTTP GraphQL Batch。

      Plug 请求参数 -> 拒绝批量传输 -> 单文档执行

  Plug 将 JSON 请求数组归一化为 `_json`，Absinthe 也接受该键和
  `operations` 作为批量包装。这里在解析操作前拒绝这些传输形状。
  """

  import Plug.Conn

  def init(options), do: options

  @doc "拒绝批量包装，单文档的 operationName 交给 Absinthe。"
  def call(conn, _options) do
    conn = fetch_query_params(conn)

    if Map.has_key?(conn.params, "_json") or Map.has_key?(conn.params, "operations") do
      body = Jason.encode!(%{errors: [%{message: "GraphQL HTTP batching is not supported."}]})

      conn
      |> put_resp_content_type("application/json")
      |> send_resp(400, body)
      |> halt()
    else
      conn
    end
  end
end
