defmodule GroupherServerWeb.ApiTokenContext do
  @moduledoc """
  验证社区 API Token、计量请求并检查 GraphQL 操作准入。

      Bearer credential -> verified Actor -> GraphQL context
  """
  import Plug.Conn

  alias GroupherServer.{Auth, Observer}
  alias GroupherServerWeb.CredentialAccess
  alias GroupherServerWeb.GraphQL.Authorization

  def init(opts), do: opts

  def call(conn, _) do
    case Authorization.credential(conn) do
      {:community, token} ->
        authenticate(conn, token)

      _ ->
        CredentialAccess.deny(conn, :api, :invalid_secret)
        Authorization.reject(conn, 401, "API_TOKEN_INVALID", "Invalid API token")
    end
  end

  def authenticate(conn, raw_token) do
    occurred_at = DateTime.utc_now(:second)
    conn = conn |> fetch_query_params() |> observe_request(occurred_at)

    with true <- Application.get_env(:groupher_server, :community_api_enabled, true),
         {:ok, :pass} <- verify_origin(conn),
         {:ok, credential} <- Auth.verify_api_credential(raw_token),
         {:ok, :pass} <- reserve_usage(conn, credential, occurred_at) do
      conn = assign(conn, :api_usage_reserved, true)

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
        conn
        |> assign(:api_usage_failed, true)
        |> Authorization.reject(503, "API_USAGE_UNAVAILABLE", "API unavailable")

      _ ->
        CredentialAccess.deny(conn, :api, :invalid_secret)
        Authorization.reject(conn, 401, "API_TOKEN_INVALID", "Invalid API token")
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

  defp reserve_usage(conn, credential, occurred_at) do
    Observer.reserve_api_request(%{
      request_id: conn.assigns[:http_request_id],
      credential_id: credential.id,
      community_ids: Enum.map(credential.grants, & &1.community_id),
      occurred_at: occurred_at
    })
  end

  defp observe_request(conn, occurred_at) do
    started = System.monotonic_time(:millisecond)

    register_before_send(conn, fn response ->
      if !response.assigns[:api_usage_failed] and response.assigns[:http_request_id] do
        attrs = %{
          request_id: response.assigns.http_request_id,
          community_id: response.assigns[:api_request_community_id],
          occurred_at: occurred_at,
          duration_ms: min(System.monotonic_time(:millisecond) - started, 2_147_483_647),
          status: response.status
        }

        if response.assigns[:api_usage_reserved] do
          Observer.complete_api_request(attrs)
        else
          Observer.record_api_request(attrs)
        end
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
