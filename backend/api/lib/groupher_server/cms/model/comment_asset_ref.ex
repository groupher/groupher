defmodule GroupherServer.CMS.Model.CommentAssetRef do
  @moduledoc """
  Ordered attachment owned by a Comment. Soft deletion retains it for recovery.

  Comment -> CommentAssetRef -> CommunityAsset
  """
  use Ecto.Schema
  alias GroupherServer.CMS
  alias CMS.Model.{Comment, CommunityAsset}

  @schema_prefix "cms"
  schema "comment_asset_refs" do
    belongs_to(:comment, Comment)
    belongs_to(:asset, CommunityAsset)
    field(:position, :integer)
    field(:visibility, Ecto.Enum, values: [:inherit, :admins_only], default: :inherit)
    timestamps(type: :utc_datetime)
  end
end
