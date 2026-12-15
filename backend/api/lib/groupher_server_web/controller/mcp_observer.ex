defmodule GroupherServerWeb.Controller.McpObserver do
  @moduledoc """
  接收持有独立采集令牌的托管 MCP Worker 摘要。

      托管 Worker -> 服务令牌校验 -> Observer 写入
  """
  use GroupherServerWeb, :controller

  alias GroupherServer.Observer
  alias GroupherServerWeb.{RequestLogger, ServiceAuth.Verifier}

  @doc "校验采集服务身份并幂等保存调用摘要。"
  def record(conn, _params) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, :mcp_observer} <- Verifier.verify_mcp_observer(token) do
      RequestLogger.bind_verified_mcp(conn)

      case Observer.mcp_call_record(conn.body_params) do
        {:ok, :pass} -> send_resp(conn, 204, "")
        {:error, %Ecto.Changeset{}} -> send_resp(conn, 422, "")
        {:error, _reason} -> send_resp(conn, 503, "")
      end
    else
      _ -> send_resp(conn, 401, "")
    end
  end

  @doc "校验采集服务身份并保存与成功调用相关的反馈。"
  def feedback(conn, _params) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, :mcp_observer} <- Verifier.verify_mcp_observer(token) do
      RequestLogger.bind_verified_mcp(conn)

      status =
        case Observer.mcp_feedback_record(conn.body_params) do
          {:ok, :accepted} -> 201
          {:ok, :duplicate} -> 200
          {:error, :feedback_pending} -> 409
          {:error, :invalid_feedback} -> 404
          {:error, :feedback_rate_limited} -> 429
          {:error, _reason} -> 503
        end

      send_resp(conn, status, "")
    else
      _ -> send_resp(conn, 401, "")
    end
  end
end
