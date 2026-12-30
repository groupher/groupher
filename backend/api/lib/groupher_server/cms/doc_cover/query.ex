defmodule GroupherServer.CMS.DocCover.Query do
  @moduledoc """
  Read projection for the public docs cover.

  A persisted Cover row selects one published Group. Card items are derived
  from that Group's direct public navigation entries:

      Page  -> page item
      Link  -> link item
      Group -> group item with recursive leaf_count and first-leaf href

  Nested descendants are never flattened into the parent Card.
  """

  require GroupherServer.CMS.Const
  require GroupherServer.CMS.DocCover.Const

  import Ecto.Query, warn: false

  alias GroupherServer.{Accounts, CMS, Repo}

  alias Accounts.Model.User

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticlePublicBody,
    Community,
    DocCoverCard,
    DocCoverPinnedDoc,
    DocsCollection,
    DocsTreeNode
  }

  alias Helper.T

  @type view :: :public | :dashboard

  @doc "Allowed cover read views."
  def view_values, do: CMS.DocCover.Const.cover_view_enum_values()

  @doc "Reads Group Cards and pinned docs for the selected Collection."
  @spec read(Community.t(), view(), User.t() | nil) :: T.domain_res(map())
  def read(%Community{} = community, view \\ CMS.DocCover.Const.cover_view(:public), actor \\ nil)
      when view in CMS.DocCover.Const.cover_view_values() do
    with {:ok, _} <- authorize_view(community, view, actor),
         {:ok, community} <- CMS.Docs.Collections.target(community, community.docs_collection_id) do
      do_read(community, view, actor)
    end
  end

  defp do_read(%Community{} = community, view, actor) do
    cards =
      DocCoverCard
      |> where([card], card.community_id == ^community.id)
      |> where([card], card.collection_id == ^community.docs_collection_id)
      |> order_by([card], asc: card.index, asc: card.id)
      |> preload(group_node: ^public_nodes(community))
      |> Repo.all()
      |> Enum.filter(&match?(%{group_node: %DocsTreeNode{type: :group}}, &1))

    pinned_docs =
      DocCoverPinnedDoc
      |> where([pin], pin.community_id == ^community.id)
      |> where([pin], pin.collection_id == ^community.docs_collection_id)
      |> order_by([pin], asc: pin.index, asc: pin.id)
      |> preload(node: ^public_nodes(community))
      |> Repo.all()
      |> Enum.filter(&match?(%{node: %DocsTreeNode{type: :page, hidden: false}}, &1))

    nodes =
      public_nodes(community)
      |> order_by([node], asc: node.index, asc: node.id)
      |> Repo.all()

    children_by_parent =
      nodes
      |> Enum.reject(&CMS.DocTree.Query.excluded_from_navigation?/1)
      |> Enum.group_by(& &1.parent_node_id)

    page_nodes = Enum.filter(nodes, &(&1.type == :page))
    public_docs_by_doc_id = public_docs_by_doc_id(community, page_nodes, pinned_docs, actor)
    pinned_docs = Enum.filter(pinned_docs, &Map.has_key?(public_docs_by_doc_id, &1.node.doc_id))
    draft_nodes_by_node_id = draft_nodes_by_node_id(community, nodes)

    {:ok,
     %{
       cards:
         Enum.map(cards, fn card ->
           group = card.group_node

           %{
             id: card.id,
             group_node_id: group.node_id,
             index: card.index,
             appearance: card.appearance || %{},
             title: group.title,
             items:
               children_by_parent
               |> Map.get(group.node_id, [])
               |> Enum.map(
                 &card_item(
                   community,
                   view,
                   public_docs_by_doc_id,
                   draft_nodes_by_node_id,
                   children_by_parent,
                   &1
                 )
               )
               |> Enum.reject(&is_nil/1)
           }
         end),
       pinned_docs:
         Enum.map(
           pinned_docs,
           &pinned_doc_map(
             community,
             view,
             public_docs_by_doc_id,
             draft_nodes_by_node_id,
             &1
           )
         )
     }}
  end

  defp authorize_view(community, :public, actor) do
    context = CMS.Gate.Context.Scope.Community.public()

    case CMS.Gate.scope(Community, actor, :read, context) do
      %Ecto.Query{} = query ->
        if Repo.exists?(where(query, [site], site.id == ^community.id)) do
          {:ok, :pass}
        else
          {:error, CMS.Communities.ErrorCat.not_exist("Community")}
        end

      {:error, _} = error ->
        error
    end
  end

  defp authorize_view(%Community{} = community, :dashboard, %User{} = actor) do
    with {:ok, :pass} <- authorize_view(community, :public, actor),
         {:ok, _canonical} <- CMS.Gate.access_check(actor, :manage_docs, community) do
      {:ok, :pass}
    end
  end

  defp authorize_view(_community, :dashboard, _actor) do
    {:error, GroupherServer.Accounts.account_login_error()}
  end

  defp card_item(
         community,
         view,
         public_docs_by_doc_id,
         draft_nodes_by_node_id,
         _children_by_parent,
         %DocsTreeNode{type: type} = node
       )
       when type in [:page, :link] do
    item = node_map(community, view, public_docs_by_doc_id, draft_nodes_by_node_id, node)

    if displayable_item?(item), do: item, else: nil
  end

  defp card_item(
         community,
         view,
         public_docs_by_doc_id,
         draft_nodes_by_node_id,
         children_by_parent,
         %DocsTreeNode{type: :group} = group
       ) do
    leaves =
      visible_leaves(
        community,
        view,
        public_docs_by_doc_id,
        draft_nodes_by_node_id,
        children_by_parent,
        group.node_id,
        MapSet.new()
      )

    case leaves do
      [] ->
        nil

      [first | _] ->
        %{
          id: group.node_id,
          node_id: group.node_id,
          type: :group,
          title: group.title,
          index: group.index,
          href: first.href,
          marker: group.marker,
          badge: group.badge,
          leaf_count: length(leaves)
        }
    end
  end

  defp card_item(_community, _view, _docs, _drafts, _children, _node), do: nil

  defp visible_leaves(
         community,
         view,
         public_docs_by_doc_id,
         draft_nodes_by_node_id,
         children_by_parent,
         parent_node_id,
         seen
       ) do
    if MapSet.member?(seen, parent_node_id) do
      []
    else
      seen = MapSet.put(seen, parent_node_id)

      children_by_parent
      |> Map.get(parent_node_id, [])
      |> Enum.flat_map(fn
        %DocsTreeNode{type: :group} = group ->
          visible_leaves(
            community,
            view,
            public_docs_by_doc_id,
            draft_nodes_by_node_id,
            children_by_parent,
            group.node_id,
            seen
          )

        %DocsTreeNode{type: type} = node when type in [:page, :link] ->
          node
          |> node_map(community, view, public_docs_by_doc_id, draft_nodes_by_node_id)
          |> displayable_item()

        _node ->
          []
      end)
    end
  end

  defp displayable_item(item), do: if(displayable_item?(item), do: [item], else: [])

  defp node_map(
         %DocsTreeNode{} = node,
         %Community{} = community,
         view,
         public_docs_by_doc_id,
         draft_nodes_by_node_id
       ) do
    node_map(community, view, public_docs_by_doc_id, draft_nodes_by_node_id, node)
  end

  defp node_map(
         %Community{} = community,
         view,
         public_docs_by_doc_id,
         draft_nodes_by_node_id,
         %DocsTreeNode{} = node
       ) do
    %{
      id: node.node_id,
      node_id: node.node_id,
      doc_id: node.doc_id,
      type: node.type,
      title: node.title,
      index: node.index,
      href:
        node_href(
          community,
          view,
          node,
          Map.get(public_docs_by_doc_id, node.doc_id),
          Map.get(draft_nodes_by_node_id, node.node_id)
        ),
      marker: node.marker,
      badge: node.badge
    }
  end

  defp pinned_doc_map(
         community,
         view,
         public_docs_by_doc_id,
         draft_nodes_by_node_id,
         %DocCoverPinnedDoc{} = pinned_doc
       ) do
    node =
      node_map(
        community,
        view,
        public_docs_by_doc_id,
        draft_nodes_by_node_id,
        pinned_doc.node
      )

    %{
      node_id: node.id,
      index: pinned_doc.index,
      appearance: pinned_doc.appearance || %{"light" => %{}, "dark" => %{}},
      href: node.href,
      doc: Map.fetch!(public_docs_by_doc_id, node.doc_id) |> Map.delete(:collection_slug)
    }
  end

  # 未列出页仅能通过显式置顶进入，公开目录无法按文章编号反查其节点。
  defp node_href(
         %Community{slug: community},
         :public,
         %DocsTreeNode{type: :page, unlisted: true, node_id: node_id},
         %{collection_slug: collection},
         _draft_node
       ) do
    query = URI.encode_query([{"collection", collection}, {"node", node_id}], :rfc3986)
    "/#{URI.encode(community, &URI.char_unreserved?/1)}/doc?" <> query
  end

  defp node_href(
         %Community{slug: community},
         :public,
         %DocsTreeNode{type: :page},
         %{inner_id: inner_id, slug: slug},
         _draft_node
       )
       when is_integer(inner_id) and inner_id > 0 do
    CMS.FrontDesk.Article.url(%{
      community_slug: community,
      thread: :doc,
      inner_id: inner_id,
      slug: slug
    })
  end

  defp node_href(_community, :public, %DocsTreeNode{type: :link, href: href}, _doc, _draft)
       when is_binary(href) and href != "" do
    href
  end

  defp node_href(%Community{slug: community}, :dashboard, %DocsTreeNode{type: :page}, _doc, %{
         doc_id: doc_id
       })
       when not is_nil(doc_id) do
    "/#{community}/doc/editor?#{URI.encode_query(%{docId: doc_id})}"
  end

  defp node_href(_community, :dashboard, %DocsTreeNode{type: :link, href: href}, _doc, _draft)
       when is_binary(href) and href != "" do
    href
  end

  defp node_href(_community, _view, _node, _doc, _draft), do: nil

  defp public_nodes(community) do
    from(node in DocsTreeNode,
      where: node.community_id == ^community.id,
      where: node.collection_id == ^community.docs_collection_id,
      where: node.stage == CMS.Const.stage(:public)
    )
  end

  defp displayable_item?(%{href: href}) when is_binary(href) and href != "", do: true
  defp displayable_item?(_item), do: false

  defp public_docs_by_doc_id(%Community{} = community, page_nodes, pinned_docs, actor) do
    doc_ids =
      [Enum.map(page_nodes, & &1.doc_id), Enum.map(pinned_docs, & &1.node.doc_id)]
      |> Enum.concat()
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    public_binding_ids = CMS.Articles.Pagination.public_binding_ids(:doc, actor)

    from(article in Article,
      join: collection in DocsCollection,
      on:
        collection.id == ^community.docs_collection_id and
          collection.community_id == ^community.id,
      join: binding in ArticleBinding,
      on: binding.article_id == article.id,
      join: public in ArticlePublic,
      on: public.article_id == article.id,
      join: body in ArticlePublicBody,
      on: body.article_id == public.article_id and body.snapshot_id == public.snapshot_id,
      where:
        binding.community_id == ^community.id and binding.id in subquery(public_binding_ids) and
          article.id in ^doc_ids,
      select: %{
        id: article.id,
        inner_id: binding.inner_id,
        collection_slug: collection.slug,
        slug: public.slug,
        title: public.title,
        thumbnail: body.thumbnail
      }
    )
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end

  defp draft_nodes_by_node_id(%Community{} = community, public_nodes) do
    node_ids = Enum.map(public_nodes, & &1.node_id)

    DocsTreeNode
    |> where([node], node.community_id == ^community.id)
    |> where([node], node.collection_id == ^community.docs_collection_id)
    |> where([node], node.stage == CMS.Const.stage(:draft))
    |> where([node], node.node_id in ^node_ids)
    |> Repo.all()
    |> Map.new(&{&1.node_id, &1})
  end
end
