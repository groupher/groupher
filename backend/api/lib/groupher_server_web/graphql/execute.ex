defmodule GroupherServerWeb.GraphQL.Execute do
  @moduledoc """
  按 Authorization 分流，分别执行普通 GraphQL 和社区 API 策略。

      HTTP 请求 -> Authorization -> BrowserCsrf / Context / ApiTokenContext -> Absinthe.Plug
  """

  @behaviour Plug

  alias GroupherServerWeb.{ApiTokenContext, Context, CredentialGraphQL}
  alias GroupherServerWeb.GraphQL.{Authorization, BatchGuard}
  alias GroupherServerWeb.Middleware.BrowserCsrf

  @impl Plug
  def init(options) do
    {community_limit, ordinary} = Keyword.pop!(options, :community_max_complexity)

    community =
      ordinary
      |> Keyword.put(:max_complexity, community_limit)
      |> Keyword.put(:before_send, {ApiTokenContext, :assign_community})

    {Absinthe.Plug.init(community), Absinthe.Plug.init(ordinary)}
  end

  @impl Plug
  def call(conn, {community, ordinary}) do
    case Authorization.credential(conn) do
      {:community, token} ->
        with %{halted: false} = conn <- ApiTokenContext.authenticate(conn, token) do
          CredentialGraphQL.call(conn, community)
        end

      {:bearer, _token} ->
        with %{halted: false} = conn <- BatchGuard.call(conn),
             %{halted: false} = conn <- Context.call(conn, require_bearer: true) do
          CredentialGraphQL.call(conn, ordinary)
        end

      :absent ->
        with %{halted: false} = conn <- BatchGuard.call(conn),
             %{halted: false} = conn <- BrowserCsrf.call(conn, ordinary),
             %{halted: false} = conn <- Context.call(conn, []) do
          Absinthe.Plug.call(conn, ordinary)
        end

      :invalid ->
        Authorization.reject(
          conn,
          401,
          GroupherServer.Auth.contract_token_invalid(),
          "Invalid Authorization"
        )
    end
  end
end
