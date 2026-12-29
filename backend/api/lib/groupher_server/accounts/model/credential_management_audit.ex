defmodule GroupherServer.Accounts.Model.CredentialManagementAudit do
  @moduledoc """
  Append-only management audit for credentials and grants.

  ## 业务位置

      [Credential / Grant] --write--> [CredentialManagementAudit]
                                           |
                                           +-- event_type, before/after, result
  """
  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.accounts()
  schema "credential_management_audits" do
    field(:credential_id, :integer)
    field(:grant_id, :integer)
    field(:actor_id, :integer)
    field(:community_id, :integer)
    field(:mode, Ecto.Enum, values: [:api, :mcp])
    field(:type, Ecto.Enum, values: [:manual, :oauth])
    field(:event_type, :string)
    field(:permissions_before, :map)
    field(:permissions_after, :map)
    field(:result, :string)
    field(:request_id, :string)
    field(:inserted_at, :utc_datetime)
  end
end
