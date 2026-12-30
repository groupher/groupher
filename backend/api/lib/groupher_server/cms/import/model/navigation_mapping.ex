defmodule GroupherServer.CMS.Import.Model.NavigationMapping do
  @moduledoc """
  记录来源节点对应的目标树节点和导航摘要。可空的导航基线用于展示上次同步的目录事实。

      来源节点键 -> 目标树节点 -> 导航摘要与可用基线
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_navigation_mappings" do
    field(:collection_mapping_id, :integer)
    field(:node_key, :string)
    field(:node_type, :string)
    field(:content_key, :string)
    field(:tree_node_id, :string)
    field(:navigation_digest, :string)
    field(:navigation_baseline, :map)
    field(:retained, :map)
    timestamps()
  end
end
