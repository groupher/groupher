defmodule GroupherServer.CMS.Interactions.Model.Publication do
  @moduledoc """
  保存每次统计发布的版本与实际确认的事件身份集合。

      ReactionStats -> Publication -> 领域订阅与恢复
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  schema "interaction_publications" do
    field(:target_type, :string)
    field(:target_ref, :string)
    field(:type, :string)
    field(:emotion, :string)
    field(:revision, :integer)
    field(:event_refs, {:array, Ecto.UUID})
    field(:published_at, :utc_datetime)
  end
end
