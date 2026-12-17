defmodule GroupherServer.Performance.SqlTrace do
  @moduledoc """
  在专属全栈 CI 采样环境中包装 Phoenix Router。

  带采样标记的 GraphQL 响应附带请求 ID、次数和耗时。普通请求直接进入 Router。

      Community SSR
        -> CI GraphQL request -> Ecto query window
        -> redacted response evidence
  """

  import Plug.Conn
  alias GroupherServer.Performance
  alias Performance.SqlCapture
  alias GroupherServerWeb.Router

  def init(opts), do: Router.init(opts)

  def call(%Plug.Conn{method: "POST", request_path: path} = conn, opts)
      when path in ["/graphql", "/graphiql"] do
    if get_req_header(conn, "x-groupher-scenario-sql") == ["1"] do
      trace(conn, opts)
    else
      Router.call(conn, opts)
    end
  end

  def call(conn, opts), do: Router.call(conn, opts)

  defp trace(conn, opts) do
    SqlCapture.with_window(Ecto.UUID.generate(), "SSRGraphQL", fn window ->
      conn
      |> register_before_send(fn response ->
        payload =
          case Jason.decode(response.resp_body || "") do
            {:ok, data} when response.status == 200 -> data
            _ -> nil
          end

        sample = SqlCapture.evidence(window, payload)

        header =
          sample
          |> Map.take([:status, :requestId, :unattributed, :elapsedUs])
          |> Map.put(:sqlCount, SqlCapture.counts(sample.queries)["sql-count"])
          |> Jason.encode!()

        put_resp_header(response, "x-groupher-scenario-sql", header)
      end)
      |> Router.call(opts)
    end)
  end
end
