defmodule GroupherServer.Accounts.Model.CredentialGrant do
  @moduledoc """
  One community grant under a credential. Permissions are an action ceiling.

  ## 业务位置

      [Credential] --1:N--> [CredentialGrant] --N:1--> [Community]
                                  |
                                  +-- permissions: action => true
  """
  use Ecto.Schema
  use Flop.Schema

  @flop_options [filterable: [], sortable: [:id], pagination_types: [:page]]

  alias GroupherServer.{Accounts, CMS}
  alias Accounts.Model.Credential
  alias CMS.Model.Community

  @schema_prefix Helper.Constant.DBPrefix.accounts()
  schema "credential_grants" do
    belongs_to(:credential, Credential)
    belongs_to(:community, Community)
    field(:permissions, :map)
    timestamps(type: :utc_datetime)
  end
end
