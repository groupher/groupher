defmodule GroupherServer.CMS.Model.CommentBody do
  @moduledoc """
  Canonical, versioned BodyBag persistence owned by one Comment.

      Comment write command
        -> CommentBody changeset
        -> cms.comment_bodies
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias GroupherServer.CMS
  alias CMS.Model.Comment
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @fields ~w(json markdown markdown_toc html plain_text digest body_hash schema_version)a

  schema "comment_bodies" do
    belongs_to(:comment, Comment)
    field(:json, :string)
    field(:markdown, :string)
    field(:markdown_toc, {:array, :map}, default: [])
    field(:html, :string)
    field(:plain_text, :string)
    field(:digest, :string)
    field(:body_hash, :string)
    field(:schema_version, :integer)
    field(:body_before_deletion, :map, load_in_query: false, redact: true)
    field(:version, :integer, default: 1)
    field(:project_selection, :any, virtual: true)
    timestamps(type: :utc_datetime)
  end

  def changeset(body, attrs) do
    body
    |> cast(attrs, [:comment_id, :version | @fields])
    |> validate_required([:comment_id, :version | @fields])
    |> unique_constraint(:comment_id)
  end

  @doc "Saves the canonical fields privately in the same update that installs the public tombstone."
  def tombstone_changeset(body, attrs) do
    body |> changeset(attrs) |> put_change(:body_before_deletion, Map.take(body, @fields))
  end

  @doc "Restores the saved fields and advances the body version again."
  def restore_changeset(body) do
    body
    |> changeset(Map.put(body.body_before_deletion, "version", body.version + 1))
    |> put_change(:body_before_deletion, nil)
  end

  @doc "Validates updates to the canonical Comment body row."
  def update_changeset(body, attrs), do: changeset(body, attrs)
end
