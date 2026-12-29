defmodule GroupherServerWeb.Schema.CMS.WidgetPublic do
  @moduledoc """
  Typed read-only fields bound to the verified Widget installation.

      Persisted document -> Widget schema -> CMS public projections
  """
  use Absinthe.Schema.Notation
  alias GroupherServer.CMS
  alias __MODULE__, as: WidgetPublic

  object :widget_public_community do
    field(:slug, non_null(:string))
    field(:title, non_null(:string))
    field(:logo, :string)
  end

  object :widget_public_item do
    field(:id, non_null(:id))
    field(:inner_id, :integer)
    field(:title, non_null(:string))
    field(:summary, :string)
    field(:url, :string)
    field(:published_at, :datetime)
    field(:group, :string)
    field(:depth, :integer)
  end

  object :widget_public_content do
    field(:view, non_null(:string))
    field(:view_all_url, non_null(:string))
    field(:items, non_null(list_of(non_null(:widget_public_item))))
  end

  object :widget_public_bootstrap do
    field(:community, non_null(:widget_public_community))
    field(:views, non_null(list_of(non_null(:string))))
    field(:content, :widget_public_content)
  end

  object :widget_public_queries do
    field :widget_bootstrap, :widget_public_bootstrap do
      resolve(&WidgetPublic.read/3)
    end

    field :widget_post_list, :widget_public_content do
      resolve(&WidgetPublic.read/3)
    end

    field :widget_kanban, :widget_public_content do
      resolve(&WidgetPublic.read/3)
    end

    field :widget_changelog, :widget_public_content do
      resolve(&WidgetPublic.read/3)
    end

    field :widget_doc_tree, :widget_public_content do
      resolve(&WidgetPublic.read/3)
    end
  end

  def read(_root, _args, %{context: %{widget_public: installation}, definition: definition}) do
    case definition.schema_node.identifier do
      :widget_bootstrap -> CMS.widget_bootstrap(installation.community)
      :widget_post_list -> CMS.widget_content(installation.community, :post)
      :widget_kanban -> CMS.widget_content(installation.community, :kanban)
      :widget_changelog -> CMS.widget_content(installation.community, :changelog)
      :widget_doc_tree -> CMS.widget_content(installation.community, :doc)
    end
  end

  def read(_root, _args, _info), do: {:error, CMS.permission_denied_error()}
end
