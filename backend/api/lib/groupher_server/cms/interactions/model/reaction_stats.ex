defmodule GroupherServer.CMS.Interactions.Model.ReactionStats do
  @moduledoc """
  保存每个规范互动维度已发布的 Bitmap、人数和版本。

      CMS.Interactions -> ReactionStats -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "interaction_reaction_stats" do
    belongs_to(:article, GroupherServer.CMS.Model.Article, type: Ecto.UUID)
    belongs_to(:comment, GroupherServer.CMS.Model.Comment)
    field(:target_type, :string)
    field(:type, :string)
    field(:emotion, :string)
    field(:user_ids, GroupherServer.CMS.Model.Interaction.RoaringBitmap)
    field(:count, :integer)
    field(:revision, :integer)
    field(:published_at, :utc_datetime)
  end
end
