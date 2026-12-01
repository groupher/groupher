defmodule GroupherServerWeb.ApiTokenContext do
  @moduledoc """
  Authenticates the API-only GraphQL transport before Absinthe execution.

      Bearer credential -> verified Actor -> GraphQL context
  """
  import Plug.Conn

  alias GroupherServer.CMS
  alias CMS.Passport.Actor

  def init(opts), do: opts

  def call(conn, _) do
    conn = fetch_query_params(conn)

    with true <- Application.get_env(:groupher_server, :community_api_enabled, true),
         {:ok, secret} <- bearer_secret(get_req_header(conn, "authorization")),
         {:ok, token} <- CMS.authenticate_api_token(secret),
         {:ok, :pass} <-
           CMS.consume_api_token_quota(
             token,
             Application.get_env(:groupher_server, :api_token_requests_per_minute, 60)
           ),
         {:ok, :pass} <- single_operation(conn.params) do
      Logger.metadata(
        api_token_id: token.id,
        user_id: token.user_id,
        community_id: token.community_id
      )

      context = %{
        cur_user: token.user,
        actor: %Actor{user: token.user, api_token: token},
        api_request: true
      }

      Absinthe.Plug.put_options(conn, context: context)
    else
      false ->
        reject(conn, 503, "API unavailable")

      {:error, :batch} ->
        reject(conn, 400, "Send a single GraphQL operation per API request")

      {:error, :limit} ->
        conn
        |> put_resp_header(
          "retry-after",
          Integer.to_string(60 - rem(System.system_time(:second), 60))
        )
        |> reject(429, "Rate limit exceeded")

      _ ->
        reject(conn, 401, "Invalid API token")
    end
  end

  defp bearer_secret([value]) do
    case :binary.split(value, " ") do
      [scheme, credential] ->
        if String.downcase(scheme, :ascii) == "bearer" do
          {:ok, String.trim_leading(credential, " ")}
        else
          {:error, :credential}
        end

      _ ->
        {:error, :credential}
    end
  end

  defp bearer_secret(_headers), do: {:error, :credential}

  defp single_operation(%{"_json" => _}), do: {:error, :batch}
  defp single_operation(%{"operations" => _}), do: {:error, :batch}
  defp single_operation(_params), do: {:ok, :pass}

  defp reject(conn, status, message) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{errors: [%{message: message}]}))
    |> halt()
  end
end
