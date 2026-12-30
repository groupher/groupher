defmodule GroupherServer.CMS.Model.DocsCollection do
  @moduledoc """
  同一社区内独立管理目录、发布和导入的文档集合。

      Community -> DocsCollection -> Tree / Queue
  """
  use Ecto.Schema
  import Ecto.Changeset
  alias Helper.Constant.DBPrefix

  @primary_key {:id, Ecto.UUID, autogenerate: true}
  @schema_prefix DBPrefix.cms()
  schema "docs_collections" do
    field(:community_id, :integer)
    field(:title, :string)
    field(:slug, :string)
    field(:archived_at, :utc_datetime)
    timestamps(type: :utc_datetime)
  end

  def changeset(collection, attrs) do
    collection
    |> cast(attrs, [:title, :slug])
    |> validate_required([:community_id, :title, :slug])
    |> validate_length(:title, max: 120)
    |> validate_length(:slug, max: 64)
    |> validate_format(:slug, ~r/\A[a-z0-9]+(-[a-z0-9]+)*\z/)
    |> unique_constraint([:community_id, :slug])
    |> foreign_key_constraint(:community_id)
  end
end
