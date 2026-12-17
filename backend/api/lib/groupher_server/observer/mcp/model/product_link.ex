defmodule GroupherServer.Observer.Mcp.Model.ProductLink do
  @moduledoc """
  保存平台 Finding 与现有社区产品资源的私有关系。

      MCP Finding -> ProductLink -> CMS 目标
  """

  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.observer()
  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "mcp_product_links" do
    field(:finding_id, Ecto.UUID)
    field(:community_id, :integer)
    field(:community_slug, :string)
    field(:target_ref, Ecto.UUID)
    field(:target_inner_id, :integer)
    field(:product_type, Ecto.Enum, values: [:feedback_post, :roadmap, :changelog])
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
