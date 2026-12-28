defmodule GroupherServerWeb.McpGraphqlContext do
  @moduledoc """
  Authenticates the MCP-only GraphQL transport before Absinthe execution.

      MCP Bearer credential -> verified authorization -> fixed operation context
  """
  import Plug.Conn

  alias GroupherServer.{Accounts, Auth}
  alias GroupherServerWeb.CredentialAccess
  alias GroupherServerWeb.McpGraphql.{Observation, Operation, Policy}
  alias GroupherServerWeb.ServiceAuth.Verifier

  def init(opts), do: opts

  def call(conn, _) do
    conn = fetch_query_params(conn)

    with true <- Application.get_env(:groupher_server, :mcp_graphql_enabled, false),
         {:ok, :post} <- post_method(conn),
         {:ok, raw_token} <- bearer_token(get_req_header(conn, "authorization")),
         {:ok, credential} <- verify_credential(raw_token) do
      conn = Observation.identify(conn, raw_token, credential.user)
      Logger.metadata(credential_id: credential.id, user_id: credential.user_id)

      case Operation.validate(conn.params, credential) do
        {:ok, operation} ->
          action = Operation.action(operation)
          community = conn.params["variables"] && conn.params["variables"]["community"]
          conn = Observation.community(conn, credential.grants, community)

          kind = if Operation.discovery?(operation), do: :discovery, else: :business

          case Policy.admit(credential, community, kind) do
            {:ok, :pass} ->
              Absinthe.Plug.put_options(conn,
                context: %{
                  cur_user: credential.user,
                  credential: credential,
                  mcp_request: true,
                  mcp_discovery: kind == :discovery,
                  mcp_action: action,
                  credential_access: CredentialAccess.metadata(conn, :mcp, credential),
                  http_request_id: conn.assigns[:http_request_id]
                }
              )

            {:error, :denied} ->
              CredentialAccess.deny(conn, :mcp, :channel_policy_denied, credential, action)
              reject(conn, 403, "MCP channel policy denied the request")

            {:error, {:limited, retry_after}} ->
              CredentialAccess.deny(conn, :mcp, :rate_limited, credential, action)

              conn
              |> put_resp_header("retry-after", Integer.to_string(retry_after))
              |> reject(429, "MCP quota exhausted")

            {:error, :unavailable} ->
              CredentialAccess.deny(conn, :mcp, :quota_unavailable, credential, action)
              reject(conn, 503, "MCP quota unavailable")
          end

        {:error, reason} when reason in [:batch, :malformed] ->
          CredentialAccess.deny(conn, :mcp, reason, credential)
          reject(conn, 400, "Invalid MCP GraphQL request")

        {:error, {:community_mismatch, action}} ->
          CredentialAccess.deny(conn, :mcp, :community_mismatch, credential, action)
          reject(conn, 403, "MCP operation is outside the authorization scope")

        {:error, reason} ->
          CredentialAccess.deny(conn, :mcp, reason, credential)
          reject(conn, 403, "MCP operation is outside the authorization scope")
      end
    else
      false ->
        reject(conn, 503, "MCP unavailable")

      {:error, :method} ->
        CredentialAccess.deny(conn, :mcp, :method)
        reject(conn, 405, "MCP GraphQL requires POST")

      _ ->
        CredentialAccess.deny(conn, :mcp, :invalid_secret)
        reject(conn, 401, "Invalid MCP authorization")
    end
  end

  defp verify_credential(token) do
    if Verifier.service_token?(token) do
      with {:ok, binding} <- Verifier.verify_mcp_delegation(token) do
        Accounts.verify_mcp_delegation(binding)
      end
    else
      Auth.verify_mcp_credential(token)
    end
  end

  defp post_method(%{method: "POST"}), do: {:ok, :post}
  defp post_method(_), do: {:error, :method}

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

  defp reject(conn, status, message) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(%{errors: [%{message: message}]}))
    |> halt()
  end
end
