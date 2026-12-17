defmodule GroupherServer.CMS.Logs.CommandEvents do
  @moduledoc """
  把 Receipt 的提交、回放、回滚或待确认结果关联到当前 HTTP 请求。

      Receipt Runner -> CommandEvents -> Observer
  """

  require Logger
  alias GroupherServer.Observer

  @doc """
  按可信请求元数据记录一次命令结果。

  ## Examples

      record(user_key, command_id, operation_ref, "committed")
  """
  def record(initiator_key, command_id, operation_ref, outcome, reason \\ nil, duration_ms \\ nil) do
    metadata = Logger.metadata()

    case {metadata[:http_request_id], metadata[:community_id]} do
      {request_id, community_id} when is_binary(request_id) and is_integer(community_id) ->
        attrs = %{
          event_id: Ecto.UUID.generate(),
          community_id: community_id,
          http_request_id: request_id,
          initiator_type: "user",
          initiator_key: initiator_key,
          command_id: command_id,
          operation_ref: operation_ref,
          component: "command",
          event: "command." <> outcome,
          level: level(outcome),
          error_code: error_code(reason),
          phase: if(outcome == "unknown", do: "confirmation", else: "command"),
          duration_ms: duration_ms,
          outcome: outcome
        }

        case Observer.diagnostic_record(attrs) do
          {:ok, event} -> {:ok, event}
          {:error, _reason} -> dropped()
        end

      _ ->
        {:ok, :pass}
    end
  rescue
    _error in [DBConnection.ConnectionError, Postgrex.Error, Ecto.NoResultsError] -> dropped()
  end

  defp level("rolled_back"), do: "error"
  defp level("unknown"), do: "warning"
  defp level(_outcome), do: "info"

  defp error_code(%{code: code}) when is_integer(code), do: Integer.to_string(code)
  defp error_code(_), do: nil

  defp dropped do
    :telemetry.execute([:groupher, :logger, :dropped], %{count: 1}, %{component: :command})
    Logger.warning("Community diagnostic command event dropped")
    {:ok, :dropped}
  end
end
