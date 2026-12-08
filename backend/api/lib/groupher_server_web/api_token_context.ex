defmodule GroupherServerWeb.ApiTokenContext do
  @moduledoc """
  Authenticates the API-only GraphQL transport before Absinthe execution.

      Bearer credential -> verified Actor -> GraphQL context
  """
  import Plug.Conn

  alias GroupherServer.Auth

  def init(opts), do: opts

  def call(conn, _) do
    conn = fetch_query_params(conn)

    with true <- Application.get_env(:groupher_server, :community_api_enabled, true),
         {:ok, :pass} <- verify_origin(conn),
         {:ok, raw_token} <- bearer_token(get_req_header(conn, "authorization")),
         {:ok, token} <- Auth.verify_api_token(raw_token),
         {:ok, :pass} <- single_operation(conn.params) do
      Logger.metadata(
        api_token_id: token.id,
        user_id: token.user_id,
        community_id: token.community_id
      )

      context = %{
        cur_user: token.user,
        api_token: token,
        api_request: true,
        http_request_id: conn.assigns[:http_request_id]
      }

      Absinthe.Plug.put_options(conn, context: context)
    else
      false ->
        reject(conn, 503, "API unavailable")

      {:error, :origin} ->
        reject(conn, 403, "Edge origin verification failed")

      {:error, :batch} ->
        reject(conn, 400, "Send a single GraphQL operation per API request")

      _ ->
        reject(conn, 401, "Invalid API token")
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

  defp bearer_token([value]) do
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

  defp bearer_token(_headers), do: {:error, :credential}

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
