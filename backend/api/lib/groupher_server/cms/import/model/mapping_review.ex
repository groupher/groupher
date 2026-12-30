defmodule GroupherServer.CMS.Import.Model.MappingReview do
  @moduledoc """
  历史来源映射的待复核范围，原始记录按 legacy_mapping_id 留存。

      历史映射 -> 按来源和目标隔离 -> 等待授权复核
  """

  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key {:legacy_mapping_id, :id, autogenerate: false}
  schema "import_mapping_reviews" do
    field(:community_id, :integer)
    field(:collection_id, Ecto.UUID)
    field(:platform, Ecto.Enum, values: [:github, :archive, :notion, :sanity])
    field(:source_ref, :string)
    field(:reason, :string)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
