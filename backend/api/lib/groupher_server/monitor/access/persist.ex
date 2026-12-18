defmodule GroupherServer.Monitor.Access.Persist do
  @moduledoc """
  尽力记录凭据访问结果并限制客户端自报字段。

      CredentialAccess -> Persist -> 访问事件
  """

  require Logger

  alias GroupherServer.{Monitor, Repo}
  alias Monitor.Access.Model.Event

  @doc "记录服务端确定的准入决策。采集失败时保留请求的原结果。"
  def record(attrs) do
    event =
      Map.merge(attrs, %{
        client: compact_identifier(attrs[:client], 80),
        client_version: compact_identifier(attrs[:client_version], 40),
        environment: Monitor.Findings.Window.environment(),
        inserted_at: DateTime.utc_now(:second)
      })

    repo = Application.get_env(:groupher_server, :credential_access_event_repo, Repo)
    opts = if Repo.in_transaction?(), do: [log: false, mode: :savepoint], else: [log: false]

    case repo.insert(struct(Event, event), opts) do
      {:ok, saved} ->
        Monitor.Collection.event(:access, :success, attrs)
        {:ok, saved}

      {:error, _} ->
        failed(attrs)
    end
  rescue
    _ -> failed(attrs)
  end

  defp compact_identifier(value, max_length)
       when is_binary(value) and byte_size(value) <= max_length do
    credential_secret? = Regex.match?(~r/\A(?:grp_|mcp_)[A-Za-z0-9_-]{43}\z/, value)

    if not credential_secret? and Regex.match?(~r/\A[A-Za-z0-9_.-]+\z/, value), do: value
  end

  defp compact_identifier(_, _), do: nil

  defp failed(attrs) do
    Monitor.Collection.event(:access, :failure, Map.put(attrs, :reason, :access_write_failed))

    Logger.warning("credential access event could not be recorded",
      request_id: attrs[:request_id]
    )

    {:error, :credential_access_not_recorded}
  end
end
