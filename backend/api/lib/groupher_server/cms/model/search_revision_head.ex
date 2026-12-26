defmodule GroupherServer.CMS.Model.SearchRevisionHead do
  @moduledoc """
  CMS 当前权威目标和绑定终止边界。

      原事务 -> 来源修订头 -> 批量证据校验
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @primary_key false
  schema "search_revision_heads" do
    field(:target_type, Ecto.Enum, values: [:article, :binding, :comment], primary_key: true)
    field(:target_ref, :string, primary_key: true)
    field(:article_id, Ecto.UUID)
    field(:thread, Ecto.Enum, values: [:post, :blog, :changelog, :doc])
    field(:state, Ecto.Enum, values: [:live, :withdrawn, :deleted])
    field(:scope_epoch, :integer)
    field(:scope_ref, :integer)
    field(:closed_article_revision, :integer)
    field(:close_reason, Ecto.Enum, values: [:move, :merge, :unbind, :purge])
    field(:revision, :integer)
    field(:last_operation_ref, Ecto.UUID)
    field(:physical_binding_id, :integer)
    field(:community_id, :integer)
    field(:community_ref, :string)
    field(:opened_epoch, :integer)
    field(:closed_epoch, :integer)
    field(:close_operation_ref, Ecto.UUID)
    timestamps(type: :utc_datetime)
  end
end
