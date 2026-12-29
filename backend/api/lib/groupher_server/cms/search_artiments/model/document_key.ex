defmodule GroupherServer.CMS.SearchArtiments.Model.DocumentKey do
  @moduledoc """
  保存外部文档所有已计划的稳定键、期望版本与已确认版本。

      Article -> document identity -> external delivery / deletion
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  schema "search_document_keys" do
    field(:provider, :string)
    field(:index_name, :string)
    field(:document_key, :string)
    field(:resource_identity, Ecto.UUID)
    field(:latest_document_revision, :integer)
    field(:confirmed_revision, :integer, default: 0)
    field(:deleted, :boolean, default: false)
    timestamps(type: :utc_datetime)
  end
end
