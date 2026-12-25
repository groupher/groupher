defmodule GroupherServer.CMS.Interactions.Model.StatsPublicationFence do
  @moduledoc """
  保存独立统计发布版本、维修状态及目标永久删除下界。

      CMS.Interactions -> StatsPublicationFence -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "interaction_publication_fences" do
    field(:target_type, :string)
    field(:target_ref, :string)
    field(:type, :string)
    field(:emotion, :string)
    field(:latest_revision, :integer, default: 0)
    field(:repair_required, :boolean, default: false)
    field(:deleted, :boolean, default: false)
    field(:deletion_revision, :integer)
    timestamps(type: :utc_datetime)
  end
end
