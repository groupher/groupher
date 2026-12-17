defmodule GroupherServerWeb.McpGraphql.Observation do
  @moduledoc """
  只向通过授权的托管 Worker 返回 Phoenix 已确认的公开账号与社区标识。

      已授权托管调用 -> Phoenix 已确认标识 -> Worker 响应头
  """
  import Plug.Conn

  alias GroupherServerWeb.{RequestLogger, ServiceAuth.Verifier}

  @doc "在验证凭据和服务委托后附上当前账号的公开标识。"
  def identify(conn, verified_token, %{login: login}) when is_binary(verified_token) do
    if Verifier.service_token?(verified_token) do
      RequestLogger.bind_verified_mcp(conn)

      conn
      |> assign(:mcp_observation, true)
      |> identifier_header("x-groupher-observer-login", login, 64)
      |> identifier_header("x-groupher-api-release", release(), 100)
    else
      conn
    end
  end

  def identify(conn, _, _), do: conn

  @doc "只从凭据预加载且与固定操作匹配的授权记录发布社区标识。"
  def community(%{assigns: %{mcp_observation: true}} = conn, grants, requested)
      when is_binary(requested) and is_list(grants) do
    case Enum.find(grants, &match?(%{community: %{slug: ^requested}}, &1)) do
      %{community: %{slug: slug, id: id}} when is_integer(id) ->
        conn
        |> identifier_header("x-groupher-observer-community", slug, 128)
        |> identifier_header("x-groupher-observer-community-id", Integer.to_string(id), 19)

      _ ->
        conn
    end
  end

  def community(conn, _, _), do: conn

  defp release do
    case Application.spec(:groupher_server, :vsn) do
      value when is_list(value) -> List.to_string(value)
      value -> value
    end
  end

  defp identifier_header(conn, header, value, max)
       when is_binary(value) and byte_size(value) <= max do
    if Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, value) do
      put_resp_header(conn, header, value)
    else
      conn
    end
  end

  defp identifier_header(conn, _, _, _), do: conn
end
