defmodule GroupherServer.CMS.Model.BindingInstance do
  @moduledoc """
  记录绑定在一个社区内的连续存续期。历史身份独立于物理绑定。

      ArticleBinding -> BindingInstances -> scope_ref
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @type t :: %__MODULE__{}

  schema "binding_instances" do
    field(:article_id, Ecto.UUID)
    field(:community_id, :integer)
    field(:community_ref, :string)
    field(:physical_binding_id, :integer)
    field(:tag_revision, :integer)
    field(:opened_at, :utc_datetime)
    field(:open_operation_ref, Ecto.UUID)
    field(:closed_at, :utc_datetime)
    field(:close_operation_ref, Ecto.UUID)
    field(:close_reason, Ecto.Enum, values: [:move, :merge, :unbind, :purge])
  end
end
