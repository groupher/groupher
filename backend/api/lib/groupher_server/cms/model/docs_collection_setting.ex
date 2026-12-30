defmodule GroupherServer.CMS.Model.DocsCollectionSetting do
  @moduledoc """
  社区默认文档集合。复合外键约束默认集合必须属于当前社区。

      Community -> DocsCollectionSetting -> default DocsCollection
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @primary_key {:community_id, :integer, autogenerate: false}
  @schema_prefix DBPrefix.cms()
  schema "docs_collection_settings" do
    field(:default_collection_id, Ecto.UUID)
  end
end
