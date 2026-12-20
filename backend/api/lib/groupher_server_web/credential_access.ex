defmodule GroupherServerWeb.CredentialAccess do
  @moduledoc """
  将 Phoenix 路由确定的准入信息传给 Monitor。

      API / MCP 路由 -> CredentialAccess -> Monitor
  """

  import Plug.Conn, only: [get_req_header: 2]

  alias GroupherServer.Monitor

  @doc "保存自报客户端名称、版本和可信的传输来源。"
  def metadata(conn, mode, credential) do
    %{
      client: single_header(conn, "x-groupher-client"),
      client_version: single_header(conn, "x-groupher-client-version"),
      transport: transport(mode, credential)
    }
  end

  @doc "记录 GraphQL 根字段执行前的渠道拒绝。"
  def deny(conn, mode, reason, credential \\ nil, action \\ nil) do
    Monitor.record_credential_access(
      Map.merge(metadata(conn, mode, credential), %{
        mode: mode,
        type: credential && credential.type,
        credential_id: credential && credential.id,
        request_id: conn.assigns[:http_request_id],
        action: action,
        stage: stage(reason),
        result: "deny",
        reason: to_string(reason)
      })
    )
  end

  defp stage(:invalid_origin), do: "origin_validation"
  defp stage(:invalid_secret), do: "credential_authentication"
  defp stage(_), do: "operation_admission"

  defp transport(:api, _), do: :http
  defp transport(:mcp, %{type: :oauth}), do: :http
  defp transport(:mcp, _), do: nil

  defp single_header(conn, key) do
    case get_req_header(conn, key) do
      [value] -> value
      _ -> nil
    end
  end
end
