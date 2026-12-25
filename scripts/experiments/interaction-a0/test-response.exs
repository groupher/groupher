defmodule InteractionA0.TestResponse do
  @moduledoc "长期复用请求进程时，回收当前 Plug Test 响应消息；只匹配当前连接。"

  def consume(%Plug.Conn{adapter: {Plug.Adapters.Test.Conn, %{ref: ref}}} = conn) do
    receive do
      {^ref, {status, headers, body}}
      when status == conn.status and headers == conn.resp_headers and body == conn.resp_body ->
        conn
    after
      0 -> raise "当前测试连接缺少匹配的响应消息"
    end
  end
end
