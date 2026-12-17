defmodule GroupherServerWeb.ApiTokenContext do
  @moduledoc """
  Authenticates the API-only GraphQL transport before Absinthe execution.

      Bearer credential -> verified Actor -> GraphQL context
  """
  import Plug.Conn

  alias GroupherServer.{Auth, Observer}
  alias GroupherServerWeb.CredentialAccess

  def init(opts), do: opts

  def call(conn, _) do
    conn = conn |> fetch_query_params() |> observe_request()

    with true <- Application.get_env(:groupher_server, :community_api_enabled, true),
         {:ok, :pass} <- verify_origin(conn),
         {:ok, raw_token} <- bearer_token(get_req_header(conn, "authorization")),
         {:ok, credential} <- Auth.verify_api_credential(raw_token) do
      admit_operation(conn, credential)
    else
      false ->
        reject(conn, 503, "API unavailable")

      {:error, :origin} ->
        CredentialAccess.deny(conn, :api, :invalid_origin)
        reject(conn, 403, "Edge origin verification failed")

      _ ->
        CredentialAccess.deny(conn, :api, :invalid_secret)
        reject(conn, 401, "Invalid API token")
    end
  end

  @doc "Confirms one community only when every returned root field has a matching execution fact."
  def assign_community(conn, %{result: %{data: data} = result, execution: %{acc: acc}})
      when is_map(data) do
    fields = Map.get(acc, :api_field_communities, %{})

    with false <- Map.has_key?(result, :errors),
         true <- MapSet.new(Map.keys(data)) == MapSet.new(Map.keys(fields)),
         [id] when is_integer(id) <- fields |> Map.values() |> Enum.uniq() do
      assign(conn, :api_request_community_id, id)
    else
      _ -> conn
    end
  end

  def assign_community(conn, _blueprint), do: conn

  defp observe_request(conn) do
    started = System.monotonic_time(:millisecond)
    at = DateTime.utc_now(:second)

    register_before_send(conn, fn response ->
      if request_id = response.assigns[:http_request_id] do
        Observer.record_api_request(%{
          request_id: request_id,
          community_id: response.assigns[:api_request_community_id],
          occurred_at: at,
          duration_ms: min(System.monotonic_time(:millisecond) - started, 2_147_483_647),
          status: response.status
        })
      end

      response
    end)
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
        reject(conn, 400, "Send a single GraphQL operation per API request")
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
