defmodule GroupherServerWeb.GraphQL.Ordinary do
  @moduledoc """
  在普通 GraphQL 入口按同一份 Absinthe 配置执行 CSRF 检查和操作。

      HTTP 请求 -> BrowserCsrf -> Context -> Absinthe.Plug
  """

  @behaviour Plug

  alias GroupherServerWeb.Context
  alias GroupherServerWeb.Middleware.BrowserCsrf

  @impl Plug
  defdelegate init(options), to: Absinthe.Plug

  @impl Plug
  def call(conn, config) do
    with %{halted: false} = conn <- BrowserCsrf.call(conn, config),
         %{halted: false} = conn <- Context.call(conn, []) do
      Absinthe.Plug.call(conn, config)
    end
  end
end
