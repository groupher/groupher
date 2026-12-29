defmodule GroupherServerWeb.RequestLoggerTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Conn

  alias GroupherServerWeb.{RequestLogger, Middleware.LoggerScope}

  setup do
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)
    :ok
  end

  test "生产格式中请求起始、完成、响应头和 assigns 共用可信 ID" do
    formatter =
      Config.Reader.read!("config/config.exs", env: :prod, target: :host)
      |> Keyword.fetch!(:logger)
      |> Keyword.fetch!(:default_formatter)

    for key <- [
          :http_request_id,
          :community_id,
          :job_id,
          :attempt,
          :command,
          :confirmation_bytes,
          :public_cache
        ] do
      assert key in Keyword.fetch!(formatter, :metadata)
    end

    for incoming <- [nil, "client-controlled-request-0001"] do
      conn = Plug.Test.conn(:get, "/request-logger-test")
      conn = if incoming, do: put_req_header(conn, "x-request-id", incoming), else: conn
      caller = self()

      output =
        capture_log(
          Keyword.put(formatter, :level, :info),
          fn ->
            conn =
              conn
              |> RequestLogger.call([])
              |> Plug.Logger.call(:info)
              |> send_resp(200, "")

            send(
              caller,
              {:request_id, conn.assigns.http_request_id, get_resp_header(conn, "x-request-id")}
            )
          end
        )

      assert_receive {:request_id, id, [id]}
      assert id != incoming
      assert output =~ "http_request_id=#{id} GET"
      assert output =~ "http_request_id=#{id} Sent 200"
    end
  end

  test "已验证的凭据在根字段边界移除，结束清理日志社区" do
    conn = RequestLogger.call(Plug.Test.conn(:get, "/"), [])
    user = %GroupherServer.Accounts.Model.User{id: 1}
    credential = %GroupherServer.Accounts.Model.Credential{id: 1, user: user}
    context = GroupherServerWeb.Schema.context(%{credential: credential})
    refute Map.has_key?(context, :credential)
    resolution = %{context: context}
    LoggerScope.call(resolution, :begin)
    LoggerScope.call(resolution, :reset)
    assert Logger.metadata()[:community_id] == nil
    assert Logger.metadata()[:http_request_id] == conn.assigns.http_request_id
  end

  test "MCP correlation is available only after verified service entry" do
    incoming = Ecto.UUID.generate()

    conn =
      Plug.Test.conn(:get, "/")
      |> Plug.Conn.put_req_header("x-groupher-mcp-request-id", incoming)
      |> RequestLogger.call([])

    assert Logger.metadata()[:mcp_request_id] == nil
    assert Logger.metadata()[:http_request_id] == conn.assigns.http_request_id
    RequestLogger.bind_verified_mcp(conn)
    assert Logger.metadata()[:mcp_request_id] == incoming
  end

  test "请求和根字段边界清理前一社区，同时保留当前请求 ID" do
    Logger.metadata(community_id: 42)
    conn = RequestLogger.call(Plug.Test.conn(:get, "/"), [])
    assert Logger.metadata()[:community_id] == nil
    Logger.metadata(community_id: 17)
    resolution = %{context: %{}}
    assert LoggerScope.call(resolution, :reset) == resolution
    assert Logger.metadata()[:community_id] == nil
    assert Logger.metadata()[:http_request_id] == conn.assigns.http_request_id
  end
end
