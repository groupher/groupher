defmodule GroupherServer.CMS.Model.PageAnnotation do
  @moduledoc """
  A page anchor and its note owned by one speech version or Comment.

  WorkingCopy / Snapshot / Comment -> PageAnnotation -> 截图与缩略图资产
  """
  use Ecto.Schema
  alias GroupherServer.CMS
  alias CMS.Model.{ArticleWorkingCopy, ArticleSnapshot, Comment, CommunityAsset}

  @schema_prefix "cms"
  schema "page_annotations" do
    belongs_to(:working_copy, ArticleWorkingCopy, type: Ecto.UUID)
    belongs_to(:snapshot, ArticleSnapshot, type: Ecto.UUID)
    belongs_to(:comment, Comment)
    belongs_to(:image_asset, CommunityAsset)
    belongs_to(:thumbnail_asset, CommunityAsset)
    field(:item_key, :string)
    field(:position, :integer)
    field(:note, :string)
    field(:anchor, :map)
    field(:visibility, Ecto.Enum, values: [:inherit, :admins_only])
    timestamps(type: :utc_datetime)
  end
end
