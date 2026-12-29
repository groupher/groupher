defmodule GroupherServer.CMS.Model.SearchRevisionStep do
  @moduledoc """
  保留原始操作和选版凭据，按已关闭范围重取评论历史。

      目标修订 -> 操作证据 -> 关闭前版本
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @primary_key false
  schema "search_revision_steps" do
    field(:target_type, Ecto.Enum, values: [:article, :binding, :comment], primary_key: true)
    field(:target_ref, :string, primary_key: true)
    field(:article_id, Ecto.UUID)
    field(:thread, Ecto.Enum, values: [:post, :blog, :changelog, :doc])
    field(:state, Ecto.Enum, values: [:live, :withdrawn, :deleted])
    field(:scope_epoch, :integer)
    field(:scope_ref, :integer)
    field(:closed_article_revision, :integer)
    field(:close_reason, Ecto.Enum, values: [:move, :merge, :unbind, :purge])
    field(:revision, :integer, primary_key: true)
    field(:operation_ref, Ecto.UUID)

    field(:action, Ecto.Enum,
      values: [
        :create,
        :publish,
        :edit,
        :withdraw,
        :restore,
        :review,
        :open,
        :close,
        :destroy,
        :delete
      ]
    )

    field(:occurred_at, :utc_datetime)
    field(:snapshot_id, Ecto.UUID)
    field(:body_version, :integer)
    field(:body_hash, :string)
    timestamps(type: :utc_datetime)
  end
end
