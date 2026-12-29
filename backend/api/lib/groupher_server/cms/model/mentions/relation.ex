defmodule GroupherServer.CMS.Model.Mentions.Relation do
  @moduledoc """
  当前引用以连续实例为主键。位置有序，原触发范围由独立凭据保存。

      稳定来源 -> Relation -> 规范目标
  """

  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key {:id, Ecto.UUID, autogenerate: false}

  schema "mention_relations" do
    field(:source_article_id, Ecto.UUID)
    field(:source_comment_id, :id)
    field(:source_parent_id, Ecto.UUID)
    field(:source_binding_ref, :id)
    field(:target_article_id, Ecto.UUID)
    field(:target_comment_id, :id)
    field(:target_parent_id, Ecto.UUID)
    field(:target_binding_ref, :id)
    field(:target_user_id, :id)
    field(:normalized_url, :string)
    field(:reference_type, Ecto.Enum, values: [:link, :inline_mention])
    field(:snapshot_id, Ecto.UUID)
    field(:comment_version, :integer)
    field(:comment_body_hash, :string)
    field(:first_seen_at, :utc_datetime)
    field(:occurrences_count, :integer)
    field(:positions, :map)
    timestamps(type: :utc_datetime)
  end
end
