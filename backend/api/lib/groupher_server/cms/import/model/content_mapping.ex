defmodule GroupherServer.CMS.Import.Model.ContentMapping do
  @moduledoc """
  维护同一来源连接和目标集合内的正文身份。基线记录上次同步事实，修订号随基线变化递增。

      集合内的来源正文键 -> Article -> 版本与同步基线
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  schema "import_content_mappings" do
    field(:community_id, :integer)
    field(:connection_id, :integer)
    field(:collection_id, Ecto.UUID)
    field(:content_key, :string)
    field(:article_id, Ecto.UUID)
    field(:baseline, :map)
    field(:revision, :integer)
    timestamps()
  end
end
