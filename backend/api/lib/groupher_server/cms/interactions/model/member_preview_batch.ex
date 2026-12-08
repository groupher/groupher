defmodule GroupherServer.CMS.Interactions.Model.MemberPreviewBatch do
  @moduledoc """
  One outstanding refresh per persisted reaction member list.
  The batch UUID fences late jobs after recovery.

      reaction list -> pending batch UUID -> scheduled job
  """

  use Ecto.Schema
  alias GroupherServer.CMS
  alias CMS.Model.{Article, Comment}
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  schema "member_preview_batches" do
    belongs_to(:article, Article, type: Ecto.UUID)
    belongs_to(:comment, Comment)
    field(:type, Ecto.Enum, values: [:upvote, :collect, :emotion])
    field(:emotion, :string)
    field(:batch_id, Ecto.UUID)
    field(:job_id, :integer)
    field(:available_at, :utc_datetime_usec)
  end
end
