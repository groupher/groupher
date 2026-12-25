defmodule GroupherServer.CMS.Interactions.Model.MemberPreview do
  @moduledoc """
  独立发布最多五位当前有效互动成员，使用自己的版本。

      CMS.Interactions -> MemberPreview -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "interaction_member_previews" do
    belongs_to(:article, GroupherServer.CMS.Model.Article, type: Ecto.UUID)
    belongs_to(:comment, GroupherServer.CMS.Model.Comment)
    field(:target_type, :string)
    field(:type, :string)
    field(:emotion, :string)
    field(:members, {:array, :integer}, default: [])
    field(:revision, :integer)
    field(:updated_at, :utc_datetime)
  end
end
