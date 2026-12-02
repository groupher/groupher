defmodule GroupherServer.Accounts.Model.ApiToken do
  @moduledoc """
  Community-scoped credential issued to one user. Only its digest is persisted.

      Community -> issued API token -> digest lookup
  """
  use Ecto.Schema
  use Flop.Schema

  @flop_options [filterable: [], sortable: [:id], pagination_types: [:page]]

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.User
  alias CMS.Model.Community

  @schema_prefix Helper.Constant.DBPrefix.account()
  schema "api_tokens" do
    belongs_to(:user, User)
    belongs_to(:community, Community)
    field(:name, :string)
    field(:prefix, :string)
    field(:token_digest, :binary, redact: true)
    field(:permissions, :map)
    field(:expires_at, :utc_datetime)
    field(:revoked_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end
end
