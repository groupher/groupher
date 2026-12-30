defmodule GroupherServer.CMS.Import.Model.CollectionMapping do
  @moduledoc """
  记录来源集合和目标集合的对应关系。连接限定来源范围，导航映射按本记录的 ID 归属。

      来源连接与集合键 -> 目标集合 -> 关联导航映射
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_collection_mappings" do
    field(:community_id, :integer)
    field(:connection_id, :integer)
    field(:collection_id, Ecto.UUID)
    field(:source_collection_key, :string)
    timestamps()
  end
end
