defmodule GroupherServerWeb.Controller.GraphQLPlayground do
  @moduledoc """
  提供 GraphQL Playground 页面。页面通过 /graphql 执行操作。

      浏览器 -> Playground HTML -> /graphql
  """

  use GroupherServerWeb, :controller

  alias Absinthe.Plug.GraphiQL.Assets

  require EEx

  EEx.function_from_file(
    :defp,
    :playground_html,
    Path.join(__DIR__, "graphql_playground.html.eex"),
    [:assets]
  )

  @doc "渲染独立的 HTML 页面。"
  def show(conn, _params) do
    conn
    |> accepts(["html"])
    |> html(playground_html(Assets.get_assets()))
  end

  @doc "以 405 拒绝其他方法。"
  def method_not_allowed(conn, _params) do
    conn
    |> put_resp_header("allow", "GET, HEAD")
    |> send_resp(405, "")
  end
end
