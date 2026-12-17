defmodule GroupherServerWeb.ApiTokenContext do
  @moduledoc """
  Authenticates the API-only GraphQL transport before Absinthe execution.

      Bearer credential -> verified Actor -> GraphQL context
  """
  import Plug.Conn

  alias GroupherServer.Auth
  alias GroupherServerWeb.CredentialAccess
  alias GroupherServerWeb.GraphQL.Authorization

  def init(opts), do: opts

  def call(conn, _) do
    conn = fetch_query_params(conn)

    with true <- Application.get_env(:groupher_server, :community_api_enabled, true),
         {:ok, :pass} <- verify_origin(conn),
         {:community, raw_token} <- Authorization.credential(conn),
         {:ok, credential} <- Auth.verify_api_credential(raw_token),
         {:ok, _event} <- CredentialAccess.record_api_request(conn, credential) do
      if conn.method == "POST" do
        admit_operation(conn, credential)
      else
        conn
        |> put_resp_header("allow", "POST")
        |> Authorization.reject(
          405,
          "API_METHOD_NOT_ALLOWED",
          "Use POST for community API requests"
        )
      end
    else
      false ->
        Authorization.reject(conn, 503, "API_UNAVAILABLE", "API unavailable")

      {:error, :origin} ->
        CredentialAccess.deny(conn, :api, :invalid_origin)
        Authorization.reject(conn, 403, "API_ORIGIN_INVALID", "Edge origin verification failed")

      {:error, :api_usage_not_recorded} ->
        Authorization.reject(conn, 503, "API_USAGE_UNAVAILABLE", "API unavailable")

      _ ->
        CredentialAccess.deny(conn, :api, :invalid_secret)
        Authorization.reject(conn, 401, "API_TOKEN_INVALID", "Invalid API token")
    end
  end

  defp admit_operation(conn, credential) do
    case single_operation(conn.params) do
      {:ok, :pass} ->
        Logger.metadata(credential_id: credential.id, user_id: credential.user_id)

        Absinthe.Plug.put_options(conn,
          context: %{
            cur_user: credential.user,
            credential: credential,
            api_request: true,
            credential_access: CredentialAccess.metadata(conn, :api, credential),
            http_request_id: conn.assigns[:http_request_id]
          }
        )

      {:error, :batch} ->
        CredentialAccess.deny(conn, :api, :batch, credential)

        Authorization.reject(
          conn,
          400,
          "API_BATCH_NOT_ALLOWED",
          "Send a single GraphQL operation per API request"
        )
    end
  end

  defp verify_origin(conn) do
    case {Application.fetch_env!(:groupher_server, :api_token_origin_secret),
          get_req_header(conn, "x-groupher-api-origin")} do
      {:local, _} ->
        {:ok, :pass}

      {secret, [proof]} when is_binary(secret) and byte_size(secret) > 0 ->
        if Plug.Crypto.secure_compare(secret, proof), do: {:ok, :pass}, else: {:error, :origin}

      _ ->
        {:error, :origin}
    end
  end

  defp single_operation(%{"_json" => _}), do: {:error, :batch}
  defp single_operation(%{"operations" => _}), do: {:error, :batch}
  defp single_operation(_params), do: {:ok, :pass}
end
