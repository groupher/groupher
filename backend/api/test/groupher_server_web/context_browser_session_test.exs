defmodule GroupherServerWeb.ContextBrowserSessionTest do
  use GroupherServer.TestMate, async: false
  import Plug.Conn
  import Plug.Test
  alias GroupherServer.{Accounts, Auth}
  alias Accounts.Profiles.BrowserSessions
  alias Auth.Contract, as: AuthContract
  alias GroupherServerWeb.Context
  alias Helper.Guardian.BrowserAccess

  test "ordinary cookies stop authenticating immediately after their Session is revoked" do
    {:ok, user} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(user)
    assert cookie_context(session.access_token).cur_user.id == user.id
    assert {:ok, :revoked} = BrowserSessions.revoke_current(session.browser_session_ref)
    context = cookie_context(session.access_token)
    assert context.auth_failure == AuthContract.session_revoked()
    refute Map.has_key?(context, :cur_user)
  end

  test "a valid JWT with a missing Session does not authenticate an ordinary browser" do
    {:ok, user} = db_insert(:user)

    {:ok, token, _} =
      BrowserAccess.encode(user, "bs_missing", DateTime.add(DateTime.utc_now(:second), 3600))

    assert cookie_context(token).auth_failure == AuthContract.session_revoked()
  end

  test "a browser session sent as Bearer uses the same verification and revocation" do
    {:ok, user} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(user)
    assert bearer_context(session.access_token).cur_user.id == user.id

    [header, payload, _signature] = String.split(session.access_token, ".")
    refute Map.has_key?(bearer_context("#{header}.#{payload}.invalid"), :cur_user)

    assert {:ok, :revoked} = BrowserSessions.revoke_current(session.browser_session_ref)
    assert bearer_context(session.access_token).auth_failure == AuthContract.session_revoked()
    refute Map.has_key?(bearer_context("malformed"), :cur_user)
  end

  test "an SDK user Bearer selects its user independently of the Cookie session" do
    {:ok, cookie_user} = db_insert(:user)
    {:ok, sdk_user} = db_insert(:user)
    {:ok, session} = BrowserSessions.create(cookie_user)
    {:ok, sdk_token, _claims} = Helper.Guardian.jwt_encode(sdk_user)
    query = "query CurrentUser { sessionState { isValid user { login } } }"

    for {token, expected} <- [{sdk_token, sdk_user.login}, {nil, cookie_user.login}] do
      conn =
        build_conn()
        |> Phoenix.ConnTest.put_req_cookie("groupher-auth.token", session.access_token)

      conn = if token, do: put_req_header(conn, "authorization", "Bearer " <> token), else: conn

      assert %{
               "data" => %{
                 "sessionState" => %{"isValid" => true, "user" => %{"login" => ^expected}}
               }
             } =
               conn |> post("/graphql", query: query) |> json_response(200)
    end

    result =
      build_conn()
      |> Phoenix.ConnTest.put_req_cookie("groupher-auth.token", session.access_token)
      |> put_req_header("authorization", "Bearer invalid-sdk")
      |> put_req_header("x-groupher-test-service-auth", "enabled")
      |> post("/graphql", query: query)

    assert %{"errors" => [_]} = json_response(result, 401)
  end

  defp bearer_context(token) do
    :get
    |> conn("/graphql")
    |> put_req_header("authorization", "Bearer #{token}")
    |> fetch_cookies()
    |> Context.build_context()
  end

  defp cookie_context(token) do
    :get
    |> conn("/graphql")
    |> put_req_header("cookie", "groupher-auth.token=#{token}")
    |> fetch_cookies()
    |> Context.build_context()
  end
end
