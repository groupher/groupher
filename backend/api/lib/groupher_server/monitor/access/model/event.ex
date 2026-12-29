defmodule GroupherServer.Monitor.Access.Model.Event do
  @moduledoc """
  一次可信入口或根字段准入决策。

      API / MCP -> Monitor -> credential_access_events
  """
  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.monitor()
  schema "credential_access_events" do
    field(:environment, :string)
    field(:credential_id, :integer)
    field(:grant_id, :integer)
    field(:community_id, :integer)
    field(:mode, Ecto.Enum, values: [:api, :mcp])
    field(:type, Ecto.Enum, values: [:manual, :oauth])
    field(:transport, Ecto.Enum, values: [:http, :stdio])
    field(:client, :string)
    field(:client_version, :string)
    field(:stage, :string)
    field(:response_key, :string)
    field(:action, :string)
    field(:result, :string)
    field(:reason, :string)
    field(:request_id, :string)
    field(:inserted_at, :utc_datetime)
  end
end
