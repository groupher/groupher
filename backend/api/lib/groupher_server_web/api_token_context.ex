defmodule GroupherServerWeb.ApiTokenContext do
  @moduledoc """
  验证社区 API Token、计量请求并检查 GraphQL 操作准入。

      Bearer credential -> verified Actor -> GraphQL context
  """
  import Plug.Conn

  alias GroupherServer.{Auth, Monitor}
  alias GroupherServerWeb.CredentialAccess
  alias GroupherServerWeb.GraphQL.{Authorization, ApiObservation}

  def authenticate(conn, raw_token) do
    occurred_at = DateTime.utc_now(:second)
    conn = conn |> fetch_query_params() |> observe_request(occurred_at)

    with true <- Application.get_env(:groupher_server, :community_api_enabled, true),
         {:ok, :pass} <- verify_origin(conn),
         {:ok, credential} <- Auth.verify_api_credential(raw_token),
         {:ok, :pass} <- reserve_usage(conn, credential, occurred_at) do
      conn =
        conn |> assign(:api_usage_reserved, true) |> assign(:api_credential_id, credential.id)

      if conn.method == "POST" do
        admit_operation(conn, credential)
      else
        CredentialAccess.deny(conn, :api, :method_not_allowed, credential)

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
        CredentialAccess.deny(conn, :api, :service_unavailable)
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

  @doc "使用独立的全部根字段目标事实与最终执行结果补齐采集摘要。"
  def assign_community(conn, blueprint) do
    assign(conn, :api_observation, ApiObservation.attributes(blueprint))
  end

  @doc "将异常的独立事实交给真实错误响应回调，不猜测或提前完成 HTTP 状态。"
  def exception_conn(%{assigns: %{api_usage_reserved: true}} = conn) do
    assign(
      conn,
      :api_observation,
      ApiObservation.exception_attributes(conn.assigns[:http_request_id])
    )
  end

  def exception_conn(conn), do: conn

  defp reserve_usage(conn, credential, occurred_at) do
    result =
      Monitor.reserve_api_request(%{
        request_id: conn.assigns[:http_request_id],
        credential_id: credential.id,
        community_ids: Enum.map(credential.grants, & &1.community_id),
        occurred_at: occurred_at
      })

    if match?({:error, _}, result) do
      CredentialAccess.deny(conn, :api, :usage_unavailable, credential)
    end

    result
  end

  defp observe_request(conn, occurred_at) do
    conn =
      conn
      |> assign(:api_occurred_at, occurred_at)
      |> assign(:api_started, System.monotonic_time(:millisecond))

    register_before_send(conn, fn response ->
      if !response.assigns[:api_usage_failed] and response.assigns[:http_request_id] do
        observation =
          response.assigns[:api_observation] ||
            ApiObservation.response_attributes(response.assigns[:http_request_id])

        finish(response, response.status, observation)
      end

      ApiObservation.clear(response.assigns[:http_request_id])
      response
    end)
  end

  defp finish(conn, status, observation) do
    attrs =
      Map.merge(observation, %{
        request_id: conn.assigns.http_request_id,
        credential_id: conn.assigns[:api_credential_id],
        occurred_at: conn.assigns.api_occurred_at,
        duration_ms:
          min(
            max(System.monotonic_time(:millisecond) - conn.assigns.api_started, 0),
            2_147_483_647
          ),
        status: status
      })

    if conn.assigns[:api_usage_reserved] do
      Monitor.complete_api_request(attrs)
    else
      Monitor.record_api_request(attrs)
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
