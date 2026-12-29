defmodule GroupherServer.CMS.SearchArtiments.Model.DeletionDelivery do
  @moduledoc """
  保存删除事务内冻结的远端键与删除下界，独立于业务资源物理删除。

      deletion intent -> durable keys -> external confirmation
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  schema "search_deletion_deliveries" do
    field(:deletion_id, Ecto.UUID)
    field(:provider, :string)
    field(:index_name, :string)
    field(:document_key, :string)
    field(:resource_identity, Ecto.UUID)
    field(:delete_revision, :integer)
    field(:state, Ecto.Enum, values: [:pending, :claimed, :confirmed, :failed], default: :pending)
    field(:attempts, :integer, default: 0)
    field(:lease_token, Ecto.UUID)
    field(:last_error, :string)
    timestamps(type: :utc_datetime)
  end
end
