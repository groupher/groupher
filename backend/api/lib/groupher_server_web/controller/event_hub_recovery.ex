defmodule GroupherServerWeb.Controller.EventHubRecovery do
  @moduledoc """
  受控恢复请求只读取 JSON 请求体。恢复主体及审计身份由浏览器会话派生。

      POST -> 独立会话与 CSRF -> 领域授权 -> 失败代次恢复
  """

  use GroupherServerWeb, :controller

  alias GroupherServerWeb.EventHubRecovery

  @doc "仅接受当前装配允许的五项恢复参数。"
  def retry(conn, _params) do
    with "" <- conn.query_string,
         {:ok, request} <- parse(conn.body_params),
         {:ok, result} <- EventHubRecovery.retry(conn, request) do
      json(conn, result)
    else
      _ -> conn |> put_status(:forbidden) |> json(%{error: "recovery_denied"})
    end
  end

  defp parse(
         %{
           "work_type" => type,
           "work_id" => id,
           "failure_generation" => generation,
           "operation_ref" => operation,
           "reason_code" => reason
         } = body
       )
       when map_size(body) == 5 and type in ["event", "work_item", "progress"] do
    {:ok,
     %{
       work_type: String.to_existing_atom(type),
       work_id: id,
       failure_generation: generation,
       operation_ref: operation,
       reason_code: reason
     }}
  end

  defp parse(_), do: {:error, :invalid_recovery}
end
