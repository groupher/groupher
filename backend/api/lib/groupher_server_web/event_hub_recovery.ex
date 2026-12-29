defmodule GroupherServerWeb.EventHubRecovery do
  @moduledoc """
  受控浏览器恢复入口。主体只从本次验证的独立浏览器会话派生。

      浏览器请求 -> 会话校验 -> 恢复事务
  """

  import Plug.Conn

  alias GroupherServer.EventHub
  alias GroupherServerWeb.{Context, Middleware.BrowserCsrf}
  alias Helper.Guardian.BrowserAccess

  @doc "只接受浏览器会话及五项操作参数。"
  def retry(%Plug.Conn{} = conn, request) do
    conn = fetch_cookies(conn)

    with true <- BrowserCsrf.verified_post?(conn),
         true <- standalone?(conn),
         {:ok, user} <- Context.authenticate_browser_session(conn),
         token when is_binary(token) <- conn.req_cookies["groupher-auth.token"],
         {:ok, %{"sid" => ref, "sub" => subject}} <- BrowserAccess.decode_claims(token),
         true <- subject == to_string(user.id) do
      EventHub.retry(request, %{user_id: user.id, session_ref: ref, token: token})
    else
      _ -> {:error, :unauthorized}
    end
  end

  def retry(_, _), do: {:error, :unauthorized}

  defp standalone?(conn) do
    Enum.all?(
      ["authorization", "x-groupher-user-authorization", "x-groupher-test-service-auth"],
      &(get_req_header(conn, &1) == [])
    )
  end
end
