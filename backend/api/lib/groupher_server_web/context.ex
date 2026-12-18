defmodule GroupherServerWeb.Context do
  @moduledoc """
  Builds the authenticated Absinthe context at the HTTP boundary.

  It resolves browser access credentials, service JWTs, delegated-user headers,
  and Session activity into the actor data consumed by resolvers.

  Business position:

      HTTP / WebSocket client
        -> Phoenix endpoint
        -> Auth credential verification
        -> Context actor projection
        -> Absinthe resolver
  """

  require GroupherServerWeb.ErrorCat
  require GroupherServer.Accounts.Profiles.ErrorCat

  @allow_test_service_auth Application.compile_env(
                             :groupher_server,
                             :allow_test_service_auth,
                             false
                           )
  @behaviour Plug

  @expected_account_header "x-groupher-expected-account"

  import Plug.Conn
  # import Ecto.Query, only: [first: 1]

  alias GroupherServer.{Accounts, FrontDesk, RequestActor}

  alias Accounts.Profiles.ErrorCat, as: ProfileErrorCat

  alias GroupherServerWeb.ServiceAuth.Verifier
  alias GroupherServerWeb.ErrorCat
  alias GroupherServerWeb.GraphQL.Authorization
  alias Helper.Guardian
  alias Helper.Guardian.BrowserAccess

  @doc "Implements the Plug initializer by passing its configuration through unchanged."
  def init(opts), do: opts

  @doc "Builds resolver context for the request and attaches its classified request actor."
  def call(conn, opts) do
    conn = fetch_cookies(conn)
    context = build_context(conn)

    case Keyword.get(opts, :require_bearer, false) && bearer_failure(context) do
      {status, code} ->
        Authorization.reject(conn, status, code, code)

      _ ->
        {conn, anonymous_session} = GroupherServer.CMS.view_tracker_anonymous_session_ensure(conn)

        context =
          context
          |> Map.put(:http_request_id, conn.assigns[:http_request_id])
          |> Map.put(:anonymous_session, anonymous_session)
          |> put_request_actor(conn)

        attach_context(conn, context)
    end
  end

  defp bearer_failure(context) do
    jwks_unavailable = GroupherServer.Auth.contract_service_jwks_unavailable()

    case context do
      %{service_auth_failure: ^jwks_unavailable} -> {503, jwks_unavailable}
      %{service_auth_failure: code} -> {401, code}
      %{delegation_auth_failure: code} -> {401, code}
      %{auth_failure: code} -> {401, code}
      %{service_actor: _actor} -> nil
      %{cur_user: _user} -> nil
      _ -> {401, GroupherServer.Auth.contract_token_invalid()}
    end
  end

  defp attach_context(conn, context) do
    case {context, get_req_header(conn, @expected_account_header)} do
      {%{cur_user: %{login: login}}, [_ | _] = expected} ->
        if expected_account?(expected, login) do
          Absinthe.Plug.put_options(conn, context: context)
        else
          conn
          |> put_resp_content_type("application/json")
          |> put_resp_header("cache-control", "no-store")
          |> send_resp(
            409,
            Jason.encode!(%{
              errors: [
                %{
                  message: "The command belongs to another account.",
                  extensions: %{code: "command_account_mismatch"}
                }
              ]
            })
          )
          |> halt()
        end

      _ ->
        Absinthe.Plug.put_options(conn, context: context)
    end
  end

  defp expected_account?(["user:" <> encoded], login)
       when byte_size(encoded) > 0 and byte_size(encoded) <= 512 do
    URI.decode(encoded) == login
  end

  defp expected_account?(_, _), do: false

  defp put_request_actor(%{service_auth_failure: code} = context, _conn) do
    Map.put(context, :request_actor_failure, code)
  end

  defp put_request_actor(%{delegation_auth_failure: code} = context, _conn) do
    Map.put(context, :request_actor_failure, code)
  end

  defp put_request_actor(%{service_actor: _actor, auth_failure: code} = context, _conn) do
    Map.put(context, :request_actor_failure, code)
  end

  defp put_request_actor(context, conn) do
    opts = request_actor_input(context)
    user_agent = conn |> get_req_header("user-agent") |> List.first()

    case RequestActor.classify(Keyword.put(opts, :user_agent, user_agent)) do
      {:ok, classification} -> Map.put(context, :request_actor, classification)
      {:error, reason} -> Map.put(context, :request_actor_failure, reason)
    end
  end

  defp request_actor_input(%{delegated_actor: delegation}), do: [delegation: delegation]
  defp request_actor_input(%{service_actor: credential}), do: [service_credential: credential]
  defp request_actor_input(%{cur_user: user}), do: [account_session: user]

  defp request_actor_input(%{anonymous_session: session}) do
    [anonymous_session: session]
  end

  defp request_actor_input(_context), do: []

  @doc "验证需要独立浏览器身份的协议入口所携带的会话 Cookie。"
  def authenticate_browser_session(conn) do
    conn = fetch_cookies(conn)

    case browser_cookie(conn.cookies) do
      {:browser, token} -> authorize_browser_token(token)
      nil -> {:error, :missing_browser_session}
    end
  end

  @doc """
  Return the current user context from the Groupher auth cookie or an
  external API bearer token.
  """
  def build_context(conn) do
    case Authorization.credential(conn) do
      {:bearer, _token} = credential ->
        case authorize_context(%{}, credential, conn) do
          %{cur_user: _} = context ->
            context |> maybe_put_test_service_actor(conn) |> maybe_bind_delegated_actor()

          context ->
            maybe_bind_delegated_actor(context)
        end

      :absent ->
        context = maybe_put_test_service_actor(%{}, conn)

        case browser_cookie(conn.cookies) do
          nil ->
            context

          credential ->
            context |> authorize_context(credential, conn) |> maybe_bind_delegated_actor()
        end

      _ ->
        %{}
    end
  end

  defp authorize_context(context, {:bearer, token} = credential, conn) do
    if Verifier.service_token?(token) do
      case Verifier.verify(token) do
        {:ok, actor} ->
          context
          |> Map.put(:service_actor, actor)
          |> maybe_put_delegated_user(conn)

        {:error, reason} ->
          Map.put(context, :service_auth_failure, service_auth_failure_code(reason))
      end
    else
      # The unverified type selects a verifier only. BrowserAccess checks the signed
      # claims and live session before assigning a user on either transport.
      browser_type = GroupherServer.Auth.phoenix_token_type()

      case Guardian.peek(token) do
        %{claims: %{"typ" => ^browser_type}} ->
          authorize_user_context(context, {:browser, token}) |> Map.delete(:browser_session_user)

        _ ->
          authorize_user_context(context, credential)
      end
    end
  end

  defp authorize_context(context, credential, _conn) do
    authorize_user_context(context, credential)
  end

  defp maybe_bind_delegated_actor(%{service_actor: service, cur_user: user} = context) do
    Map.put_new(context, :delegated_actor, %{service_actor: service, user_actor: user})
  end

  defp maybe_bind_delegated_actor(context), do: context

  defp service_auth_failure_code(ErrorCat.error_pattern(reason: :jwks_unavailable)) do
    GroupherServer.Auth.contract_service_jwks_unavailable()
  end

  defp service_auth_failure_code(_reason) do
    GroupherServer.Auth.contract_service_token_invalid()
  end

  @test_service_actors %{
    "enabled" => %{
      audience: "test:any",
      scopes: MapSet.new(["*", "content:history:browser"])
    },
    "import" => %{
      audience: "phoenix:import-api",
      scopes: MapSet.new(["import:write"])
    },
    "import-no-scope" => %{
      audience: "phoenix:import-api",
      scopes: MapSet.new([])
    }
  }

  defp maybe_put_test_service_actor(%{service_actor: _} = context, _conn), do: context

  defp maybe_put_test_service_actor(context, conn) do
    if @allow_test_service_auth and Application.get_env(:groupher_server, :env) == :test do
      with [profile] <- get_req_header(conn, "x-groupher-test-service-auth"),
           %{} = actor <- Map.get(@test_service_actors, profile) do
        Map.put(
          context,
          :service_actor,
          Map.merge(actor, %{subject: "service:test-suite", token_id: "test-suite"})
        )
      else
        _ -> context
      end
    else
      context
    end
  end

  defp maybe_put_delegated_user(context, conn) do
    case get_req_header(conn, "x-groupher-user-authorization") do
      [] ->
        context

      ["Bearer " <> token] ->
        case authorize_browser_token(token) do
          {:ok, cur_user} ->
            context
            |> Map.put(:cur_user, cur_user)
            |> Map.put(:delegated_actor, %{
              service_actor: context.service_actor,
              user_actor: cur_user
            })

          {:error, reason} ->
            Map.put(context, :delegation_auth_failure, browser_auth_failure_code(reason))
        end

      _malformed ->
        Map.put(context, :delegation_auth_failure, GroupherServer.Auth.contract_token_invalid())
    end
  end

  defp authorize_browser_token(token) do
    with {:ok, claims} <- BrowserAccess.decode_claims(token),
         {:ok, cur_user} <- load_user(%{id: claims["sub"]}),
         true <-
           GroupherServer.Accounts.profiles_browser_sessions_active_for_user?(
             cur_user.id,
             claims["sid"]
           ) do
      {:ok, cur_user}
    else
      # Missing, revoked, and otherwise inactive Sessions share one terminal result.
      false -> {:error, GroupherServer.Accounts.session_revoked_error()}
      error -> error
    end
  end

  defp authorize_user_context(context, credential) do
    case authorize(credential) do
      {:ok, cur_user} when elem(credential, 0) == :browser ->
        Map.merge(context, %{cur_user: cur_user, browser_session_user: cur_user})

      {:ok, cur_user} ->
        Map.put(context, :cur_user, cur_user)

      {:error, reason} ->
        maybe_put_browser_auth_failure(context, credential, reason)
    end
  end

  defp maybe_put_browser_auth_failure(context, {:browser, _token}, reason) do
    Map.put(context, :auth_failure, browser_auth_failure_code(reason))
  end

  defp maybe_put_browser_auth_failure(context, _token, _reason), do: context

  defp browser_auth_failure_code(:token_expired) do
    GroupherServer.Auth.contract_token_expired()
  end

  defp browser_auth_failure_code(ProfileErrorCat.error_pattern(reason: :session_revoked)) do
    GroupherServer.Auth.contract_session_revoked()
  end

  defp browser_auth_failure_code(_reason), do: GroupherServer.Auth.contract_token_invalid()

  # --------------------------------------------------
  # Session credentials must satisfy the V1 issuer/audience/type/session claims.
  # External bearer-token contracts retain their own Guardian verification path.
  # --------------------------------------------------
  defp browser_cookie(%{"groupher-auth.token" => token}), do: {:browser, token}
  defp browser_cookie(_cookies), do: nil

  defp authorize({:browser, token}) do
    authorize_browser_token(token)
  end

  defp authorize({:bearer, token}) do
    with {:ok, claims, _info} <- Guardian.jwt_decode(token) do
      load_user(claims)
    end
  end

  defp load_user(%{id: id}) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> load_user(%{id: id})
      _ -> {:error, "invalid user id in access claims"}
    end
  end

  defp load_user(%{id: id}) when is_integer(id) do
    case FrontDesk.fresh_user(id) do
      {:ok, user} ->
        {:ok, user}

      {:error, _} ->
        {:error, "user is not exist, try revoke token, or if you in dev env run the seeds first."}
    end
  end
end
