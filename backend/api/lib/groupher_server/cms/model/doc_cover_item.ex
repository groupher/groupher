defmodule GroupherServer.CMS.Model.DocCoverItem do
  @moduledoc """
  One page shown inside a docs cover card.

      doc_cover_cards
             |
             v
      doc_cover_items.node_id  --->  doc_tree_nodes(type=page, published)

  `hidden` and `appearance` are cover-local. They survive future publish sync.
  """

  use Ecto.Schema
  use Accessible

  import Ecto.Changeset

  alias __MODULE__
  alias GroupherServer.CMS
  alias CMS.Model.{Community, DocCoverCard, DocsTreeNode}
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()
  @timestamps_opts [type: :utc_datetime]

  @required_fields ~w(community_id collection_id cover_card_id node_id index)a
  @optional_fields ~w(hidden appearance)a

  @type t :: %DocCoverItem{}
  schema "doc_cover_items" do
    belongs_to(:community, Community)
    field(:collection_id, Ecto.UUID)
    belongs_to(:cover_card, DocCoverCard)
    belongs_to(:node, DocsTreeNode)

    field(:index, :integer, default: 0)
    field(:hidden, :boolean, default: false)
    field(:appearance, :map, default: %{})

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(%DocCoverItem{} = item, attrs) do
    item
    |> cast(attrs, @required_fields ++ @optional_fields)
    |> validate_required(@required_fields)
    |> foreign_key_constraint(:collection_id)
    |> validate_number(:index, greater_than_or_equal_to: 0)
    |> foreign_key_constraint(:community_id)
    |> foreign_key_constraint(:cover_card_id)
    |> foreign_key_constraint(:node_id)
    |> unique_constraint(:node_id, name: :doc_cover_items_cover_card_node_index)
  end

  @doc false
  def update_changeset(%DocCoverItem{} = item, attrs), do: changeset(item, attrs)
end
