defmodule GroupherServer.Accounts.Model.Credential do
  @moduledoc """
  A channel credential owned by one user. Grants are stored separately.

      User -> credential -> grants
  """
  use Ecto.Schema
  use Flop.Schema

  @flop_options [filterable: [], sortable: [:id], pagination_types: [:page]]

  alias GroupherServer.Accounts
  alias Accounts.Model.{CredentialGrant, User}

  @schema_prefix Helper.Constant.DBPrefix.accounts()
  schema "credentials" do
    belongs_to(:user, User)
    belongs_to(:issuer, User, foreign_key: :issuer_id)
    field(:mode, Ecto.Enum, values: [:api, :mcp])
    field(:type, Ecto.Enum, values: [:manual, :oauth])
    field(:authorization_id, Ecto.UUID)
    field(:client_id, :string)
    field(:name, :string)
    field(:secret_prefix, :string)
    field(:secret_digest, :binary, redact: true)
    field(:expires_at, :utc_datetime)
    field(:revoked_at, :utc_datetime)
    field(:last_used_at, :utc_datetime)
    has_many(:grants, CredentialGrant)
    timestamps(type: :utc_datetime)
  end
end
