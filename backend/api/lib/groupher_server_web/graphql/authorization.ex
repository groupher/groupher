defmodule GroupherServerWeb.GraphQL.Authorization do
  @moduledoc """
  在 GraphQL 执行前识别唯一的 Authorization 请求头。

      HTTP Authorization -> Authorization -> 社区 Token / 普通 Bearer / Cookie
  """

  import Plug.Conn

  def credential(conn) do
    case get_req_header(conn, "authorization") do
      [] -> :absent
      [value] -> parse(value)
      _ -> :invalid
    end
  end

  def reject(conn, status, code, message) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(
      status,
      Jason.encode!(%{errors: [%{message: message, extensions: %{code: code}}]})
    )
    |> halt()
  end

  defp parse(value) do
    case Regex.run(~r/\Abearer +([^\s,]+)\z/i, value, capture: :all_but_first) do
      ["grp_" <> _ = token] -> {:community, token}
      [token] -> {:bearer, token}
      _ -> :invalid
    end
  end
end
