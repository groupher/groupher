defmodule GroupherServerWeb.Controller.McpAuthorization do
  @moduledoc """
  Handles the MCP Worker's bound authorization issuance and status.

      MCP Worker -> Auth lifecycle token -> Phoenix credential
  """
  use GroupherServerWeb, :controller

  require GroupherServerWeb.ErrorCat

  alias GroupherServer.{Accounts, Auth}
  alias GroupherServerWeb.{Context, ErrorCat, RequestLogger}
  alias GroupherServerWeb.ServiceAuth.Verifier

  @doc "Confirms that the credential is still eligible for OAuth issuance."
  def check(conn, _params) do
    with true <- Application.get_env(:groupher_server, :mcp_graphql_enabled, false),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, binding} <- Verifier.verify_mcp_lifecycle(token) do
      RequestLogger.bind_verified_mcp(conn)

      case Accounts.check_mcp_authorization(binding) do
        {:ok, _} ->
          send_resp(conn, 204, "")

        {:error, :invalid_token} ->
          conn |> put_status(410) |> json(%{error: "credential_inactive"})

        {:error, _} ->
          send_resp(conn, 503, "")
      end
    else
      false -> send_resp(conn, 503, "")
      {:error, ErrorCat.error_pattern(reason: :jwks_unavailable)} -> send_resp(conn, 503, "")
      _ -> send_resp(conn, 401, "")
    end
  end

  @doc "Revokes a bound credential when provider completion did not return a consent redirect."
  def cancel(conn, _params) do
    with true <- Application.get_env(:groupher_server, :mcp_graphql_enabled, false),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, binding} <- Verifier.verify_mcp_lifecycle(token) do
      RequestLogger.bind_verified_mcp(conn)

      case Accounts.cancel_mcp_authorization(
             binding,
             conn.assigns[:http_request_id] || Ecto.UUID.generate()
           ) do
        {:ok, _} -> send_resp(conn, 204, "")
        {:error, :invalid_token} -> send_resp(conn, 410, "")
        {:error, _} -> send_resp(conn, 503, "")
      end
    else
      false -> send_resp(conn, 503, "")
      {:error, ErrorCat.error_pattern(reason: :jwks_unavailable)} -> send_resp(conn, 503, "")
      _ -> send_resp(conn, 401, "")
    end
  end

  @doc "Requires independent browser and signed Worker identities for consent."
  def issue(conn, _params) do
    with true <- Application.get_env(:groupher_server, :mcp_graphql_enabled, false),
         ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, binding} <- Verifier.verify_mcp_issue(token),
         {:ok, user} <- Context.authenticate_browser_session(conn) do
      RequestLogger.bind_verified_mcp(conn)

      actions =
        GroupherServerWeb.Schema.PublicContract.grant_options(
          GroupherServerWeb.Schema,
          :mcp,
          :oauth
        )

      grants =
        case binding.community do
          nil -> []
          slug -> [%{community: slug, permissions: %{"analysis.web.read" => true}}]
        end

      case Auth.issue_mcp_credential(
             user,
             binding,
             grants,
             actions,
             conn.assigns[:http_request_id] || Ecto.UUID.generate()
           ) do
        {:ok, credential} -> json(conn, %{id: to_string(credential.id)})
        {:error, _} -> send_resp(conn, 403, "")
      end
    else
      false -> send_resp(conn, 503, "")
      {:error, ErrorCat.error_pattern(reason: :jwks_unavailable)} -> send_resp(conn, 503, "")
      _ -> send_resp(conn, 401, "")
    end
  end
end
