defmodule GroupherServer.CMS.DocCover.Persist do
  @moduledoc """
  Write operations for the save-immediate docs cover.

      command callback(draft id)
                |
                v
      doc_tree_nodes(stage=draft, node_id)
                |
                v
      doc_tree_nodes(stage=public, same node_id)
                |
                v
      doc_cover_cards/items/pinned_docs

  Public cover rows never reference draft nodes. If a draft node has not been
  published yet, writes fail with a product-facing warning error.

  Business position:

      GraphQL resolver / job
        -> CMS facade
        -> Persist
        -> Repo / external boundary
  """

  require GroupherServer.CMS.DocTree.Const
  require GroupherServer.CMS.Const

  import Ecto.Query, warn: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.ErrorCat
  alias CMS.DocCover.Sync, as: CoverSync

  alias CMS.Model.{
    Community,
    ArticlePublic,
    ArticleWorkingCopy,
    DocCoverCard,
    DocCoverItem,
    DocCoverPinnedDoc,
    DocsTreeNode
  }

  alias Helper.{ORM, T}

  @tree_node_type_page CMS.DocTree.Const.tree_node_type(:page)

  @doc """
  Adds one published Group as a Cover Card.

  Existing ancestor Cards reject the operation. Existing descendant Cards are
  replaced atomically and the new parent Card takes their earliest position.

  ## Examples

      Persist.add_card(community, group_node_id)
      #=> {:ok, %{id: card_id}}
  """
  @spec add_card(Community.t(), T.id()) :: T.domain_res(map())
  def add_card(%Community{docs_collection_id: nil}, _value) do
    {:error, :invalid_docs_site}
  end

  def add_card(%Community{} = community, draft_group_node_id) do
    with {:ok, published_group} <- resolve_published_group(community, draft_group_node_id),
         {:ok, replacement_index} <- replace_descendant_cards(community, published_group),
         {:ok, cover_card} <- CoverSync.ensure_cover_card(community, published_group),
         {:ok, _} <- place_cover_card(community, cover_card, replacement_index) do
      {:ok, card_result(cover_card, published_group, replacement_index)}
    end
  end

  @doc """
  Removes one cover card by draft source node id.

  ## Examples

      Persist.remove_card(community, group_node_id)
      #=> {:ok, %{id: card_id}}
  """
  @spec remove_card(Community.t(), T.id()) :: T.domain_res(map())
  def remove_card(%Community{docs_collection_id: nil}, _value) do
    {:error, :invalid_docs_site}
  end

  def remove_card(%Community{} = community, draft_group_node_id) do
    with {:ok, published_source} <- resolve_published_group(community, draft_group_node_id),
         {:ok, cover_card} <-
           ORM.find_by(DocCoverCard,
             community_id: community.id,
             collection_id: community.docs_collection_id,
             group_node_id: published_source.id
           ),
         {:ok, _deleted} <- ORM.delete(cover_card) do
      {:ok, card_result(cover_card, published_source)}
    end
  end

  defp find_cover(schema, community, filters) do
    ORM.find_by(
      schema,
      [
        community_id: community.id,
        collection_id: community.docs_collection_id
      ] ++ filters
    )
  end

  defp card_result(%DocCoverCard{} = card, published_group, index \\ nil) do
    %{
      id: card.id,
      group_node_id: published_group.node_id,
      index: index || card.index,
      title: published_group.title,
      appearance: card.appearance || %{}
    }
  end

  @doc """
  Updates cover-local visibility for one published page.

  ## Examples

      Persist.set_item_hidden(community, item_id, true)
      #=> {:ok, %DocCoverItem{}}
  """
  @spec set_item_hidden(Community.t(), T.id(), boolean()) ::
          T.domain_res(DocCoverItem.t())
  def set_item_hidden(%Community{docs_collection_id: nil}, _value, _extra) do
    {:error, :invalid_docs_site}
  end

  def set_item_hidden(%Community{} = community, cover_item_id, hidden)
      when is_boolean(hidden) do
    with {:ok, item} <- find_cover(DocCoverItem, community, id: cover_item_id) do
      ORM.update(item, %{hidden: hidden})
    end
  end

  @doc """
  Updates cover-local appearance for one cover card.

  ## Examples

      Persist.update_card_appearance(community, card_id, %{light: %{}})
      #=> {:ok, %DocCoverCard{}}
  """
  @spec update_card_appearance(Community.t(), T.id(), map()) ::
          T.domain_res(DocCoverCard.t())
  def update_card_appearance(%Community{docs_collection_id: nil}, _value, _extra) do
    {:error, :invalid_docs_site}
  end

  def update_card_appearance(
        %Community{} = community,
        cover_card_id,
        appearance
      )
      when is_map(appearance) do
    with {:ok, group} <- find_cover(DocCoverCard, community, id: cover_card_id) do
      ORM.update(group, %{appearance: appearance})
    end
  end

  @doc """
  Updates cover-local appearance for one cover item.

  ## Examples

      Persist.update_item_appearance(community, item_id, %{light: %{}})
      #=> {:ok, %DocCoverItem{}}
  """
  @spec update_item_appearance(Community.t(), T.id(), map()) ::
          T.domain_res(DocCoverItem.t())
  def update_item_appearance(%Community{docs_collection_id: nil}, _value, _extra) do
    {:error, :invalid_docs_site}
  end

  def update_item_appearance(
        %Community{} = community,
        cover_item_id,
        appearance
      )
      when is_map(appearance) do
    with {:ok, item} <- find_cover(DocCoverItem, community, id: cover_item_id) do
      ORM.update(item, %{appearance: appearance})
    end
  end

  @doc """
  Reorders cover cards by cover card ids.

  ## Examples

      Persist.reorder_cards(community, card_ids)
      #=> {:ok, %{done: true}}
  """
  @spec reorder_cards(Community.t(), list(T.id())) :: T.domain_res(map())
  def reorder_cards(%Community{docs_collection_id: nil}, _value) do
    {:error, :invalid_docs_site}
  end

  def reorder_cards(%Community{} = community, ids) when is_list(ids) do
    with {:ok, _} <- validate_unique_ids(ids, "Doc cover card order contains duplicate cards."),
         groups_by_id <- cover_cards_by_id(community, ids),
         {:ok, groups} <- ordered_cover_cards(groups_by_id, community, ids),
         {:ok, _} <- batch_reindex_groups(community, groups) do
      {:ok, %{done: true}}
    end
  end

  @doc """
  Reorders cover items inside one cover card by cover item ids.

  ## Examples

      Persist.reorder_items(community, card_id, item_ids)
      #=> {:ok, %{done: true}}
  """
  @spec reorder_items(Community.t(), T.id(), list(T.id())) :: T.domain_res(map())
  def reorder_items(%Community{docs_collection_id: nil}, _value, _extra) do
    {:error, :invalid_docs_site}
  end

  def reorder_items(%Community{} = community, cover_card_id, ids)
      when is_list(ids) do
    with {:ok, cover_card} <-
           find_cover(DocCoverCard, community, id: cover_card_id),
         {:ok, _} <- validate_unique_ids(ids, "Doc cover item order contains duplicate items."),
         items_by_id <- cover_items_by_id(community, cover_card, ids),
         {:ok, items} <- ordered_cover_items(items_by_id, community, cover_card, ids),
         {:ok, _} <- batch_reindex_items(community, cover_card, items) do
      {:ok, %{done: true}}
    end
  end

  @doc """
  Pins one clean published page to the top cover area.

  ## Examples

      Persist.pin_doc(community, page_node_id)
      #=> {:ok, %DocCoverPinnedDoc{}}
  """
  @spec pin_doc(Community.t(), T.id()) :: T.domain_res(DocCoverPinnedDoc.t())
  def pin_doc(%Community{docs_collection_id: nil}, _value) do
    {:error, :invalid_docs_site}
  end

  def pin_doc(%Community{} = community, draft_node_id) do
    with {:ok, page} <- resolve_published_page(community, draft_node_id) do
      case find_cover(DocCoverPinnedDoc, community, node_id: page.id) do
        {:ok, pinned_doc} ->
          {:ok, pinned_doc}

        {:error, _} ->
          create_pinned_doc(community, page)
      end
    end
  end

  defp create_pinned_doc(community, page) do
    case ensure_clean_published(community, page) do
      {:ok, _} ->
        ORM.create(DocCoverPinnedDoc, %{
          community_id: community.id,
          collection_id: community.docs_collection_id,
          node_id: page.id,
          index: next_pinned_index(community),
          appearance: %{"light" => %{}, "dark" => %{}}
        })

      error ->
        error
    end
  end

  @doc """
  Removes one pinned cover doc by draft page id.

  ## Examples

      Persist.unpin_doc(community, page_node_id)
      #=> {:ok, %DocCoverPinnedDoc{}}
  """
  @spec unpin_doc(Community.t(), T.id()) :: T.domain_res(DocCoverPinnedDoc.t())
  def unpin_doc(%Community{docs_collection_id: nil}, _value) do
    {:error, :invalid_docs_site}
  end

  def unpin_doc(%Community{} = community, draft_node_id) do
    with {:ok, page} <- resolve_published_page(community, draft_node_id),
         {:ok, pinned_doc} <-
           find_cover(DocCoverPinnedDoc, community, node_id: page.id) do
      ORM.delete(pinned_doc)
    end
  end

  @doc """
  Reorders the complete pinned-doc collection by public node identifier.

  ## Examples

      Persist.reorder_pinned_docs(community, node_ids)
      #=> {:ok, :pass}
  """
  @spec reorder_pinned_docs(Community.t(), list(T.id())) :: T.domain_res(map())
  def reorder_pinned_docs(%Community{docs_collection_id: nil}, _value) do
    {:error, :invalid_docs_site}
  end

  def reorder_pinned_docs(%Community{} = community, node_ids)
      when is_list(node_ids) do
    nodes =
      from(n in DocsTreeNode,
        where: n.community_id == ^community.id,
        where: n.collection_id == ^community.docs_collection_id,
        where: n.stage == CMS.Const.stage(:public)
      )

    pinned_docs =
      DocCoverPinnedDoc
      |> where([p], p.community_id == ^community.id)
      |> where([p], p.collection_id == ^community.docs_collection_id)
      |> lock("FOR UPDATE")
      |> preload(node: ^nodes)
      |> Repo.all()

    current_ids = for %{node: %DocsTreeNode{} = node} <- pinned_docs, do: node.node_id

    with true <- length(current_ids) == length(pinned_docs),
         {:ok, _} <- validate_complete_node_set(node_ids, current_ids) do
      pinned_by_node_id = Map.new(pinned_docs, &{&1.node.node_id, &1})
      ordered = Enum.map(node_ids, &Map.fetch!(pinned_by_node_id, to_string(&1)))
      reindex_pinned_docs(community, ordered)
    else
      false -> {:error, :invalid_docs_site}
      error -> error
    end
  end

  defp reindex_pinned_docs(community, pinned_docs) do
    case batch_reindex_pinned_docs(community, pinned_docs) do
      {:ok, _} -> {:ok, %{done: true}}
      error -> error
    end
  end

  @doc """
  Updates the Light/Dark appearance for one pinned card.

  ## Examples

      Persist.update_pinned_doc_appearance(community, page_node_id, appearance)
      #=> {:ok, %DocCoverPinnedDoc{}}
  """
  @spec update_pinned_doc_appearance(Community.t(), T.id(), map()) ::
          T.domain_res(DocCoverPinnedDoc.t())
  def update_pinned_doc_appearance(%Community{docs_collection_id: nil}, _value, _extra) do
    {:error, :invalid_docs_site}
  end

  def update_pinned_doc_appearance(
        %Community{} = community,
        draft_node_id,
        appearance
      )
      when is_map(appearance) do
    with {:ok, page} <- resolve_published_page(community, draft_node_id),
         {:ok, pinned_doc} <-
           find_cover(DocCoverPinnedDoc, community, node_id: page.id),
         {:ok, appearance} <- normalize_appearance(appearance) do
      ORM.update(pinned_doc, %{appearance: appearance})
    end
  end

  defp ensure_clean_published(%Community{} = community, page) do
    with %ArticlePublic{} = public <- Repo.get(ArticlePublic, page.doc_id),
         true <- page.community_id == community.id do
      Repo.all(from(w in ArticleWorkingCopy, where: w.article_id == ^page.doc_id))
      |> Enum.reduce_while({:ok, :pass}, fn work, _ ->
        case CMS.Articles.WorkingCopy.Diff.compare(work.id, public.snapshot_id) do
          {:ok, diff} ->
            if diff.body.equal and map_size(diff.fields) == 0 and diff.tags.added == [] and
                 diff.tags.removed == [] and not diff.cover_edit and not diff.asset_refs do
              {:cont, {:ok, :pass}}
            else
              {:halt,
               {:error,
                ErrorCat.custom("Publish the latest doc changes before pinning it to cover.")}}
            end

          {:error, _} = error ->
            {:halt, error}
        end
      end)
    else
      _ -> {:error, ErrorCat.custom("This doc has not been published yet.")}
    end
  end

  defp validate_complete_node_set(node_ids, current_ids) do
    requested = Enum.map(node_ids, &to_string/1)

    cond do
      length(requested) != length(Enum.uniq(requested)) ->
        {:error, ErrorCat.custom("Pinned doc order contains duplicate nodes.")}

      MapSet.new(requested) != MapSet.new(current_ids) ->
        {:error,
         ErrorCat.custom("Pinned doc order must contain the complete current collection.")}

      true ->
        {:ok, :pass}
    end
  end

  defp normalize_appearance(appearance) do
    light = Map.get(appearance, "light", Map.get(appearance, :light, %{})) || %{}
    dark = Map.get(appearance, "dark", Map.get(appearance, :dark, %{})) || %{}

    if is_map(light) and is_map(dark) do
      {:ok, %{"light" => light, "dark" => dark}}
    else
      {:error, ErrorCat.custom("Pinned doc appearance must contain Light and Dark maps.")}
    end
  end

  defp resolve_published_group(%Community{} = community, draft_node_id) do
    with {:ok, published} <- resolve_published_node(community, draft_node_id),
         true <- published.type == :group do
      {:ok, published}
    else
      false ->
        {:error, ErrorCat.custom("A Cover Card must reference a published Group.")}

      error ->
        error
    end
  end

  defp resolve_published_page(%Community{} = community, draft_node_id) do
    with {:ok, published} <- resolve_published_node(community, draft_node_id),
         {:ok, _} <-
           expect_type(published, @tree_node_type_page, "This doc has not been published yet.") do
      {:ok, published}
    end
  end

  defp resolve_published_node(%Community{} = community, draft_node_id) do
    case Repo.get_by(DocsTreeNode,
           community_id: community.id,
           collection_id: community.docs_collection_id,
           stage: :public,
           node_id: to_string(draft_node_id)
         ) do
      %DocsTreeNode{} = published -> {:ok, published}
      nil -> {:error, ErrorCat.custom("Publish it before adding it to cover.")}
    end
  end

  defp expect_type(%DocsTreeNode{type: type}, type, _message), do: {:ok, :pass}
  defp expect_type(_node, _type, message), do: {:error, ErrorCat.custom(message)}

  defp descendant_nodes(children_by_parent, parent_node_id, seen) do
    if MapSet.member?(seen, parent_node_id) do
      []
    else
      seen = MapSet.put(seen, parent_node_id)

      children_by_parent
      |> Map.get(parent_node_id, [])
      |> Enum.flat_map(fn child ->
        [child | descendant_nodes(children_by_parent, child.node_id, seen)]
      end)
    end
  end

  defp replace_descendant_cards(%Community{} = community, %DocsTreeNode{} = group_node) do
    nodes =
      DocsTreeNode
      |> where([n], n.community_id == ^community.id)
      |> where([n], n.collection_id == ^community.docs_collection_id)
      |> where([n], n.stage == CMS.Const.stage(:public))
      |> Repo.all()

    children = Enum.group_by(nodes, & &1.parent_node_id)
    descendants = descendant_nodes(children, group_node.node_id, MapSet.new())
    leaves = Enum.filter(descendants, &(&1.type in [:page, :link]))

    with {:ok, _} <- ensure_has_leaves(leaves) do
      parents = Map.new(nodes, &{&1.node_id, &1})
      ancestors = ancestor_ids(parents, group_node.parent_node_id, MapSet.new())
      descendant_ids = Enum.map(descendants, & &1.id)
      related_ids = MapSet.to_list(ancestors) ++ descendant_ids

      cards =
        DocCoverCard
        |> where([card], card.community_id == ^community.id)
        |> where([card], card.collection_id == ^community.docs_collection_id)
        |> where([card], card.group_node_id in ^related_ids)
        |> Repo.all()

      if Enum.any?(cards, &MapSet.member?(ancestors, &1.group_node_id)) do
        {:error, ErrorCat.custom("This Group is already represented by an ancestor Cover Card.")}
      else
        delete_descendant_cards(community, cards)
      end
    end
  end

  defp ancestor_ids(nodes, node_id, seen) do
    case Map.get(nodes, node_id) do
      nil ->
        seen

      node ->
        if MapSet.member?(seen, node.id) do
          seen
        else
          ancestor_ids(nodes, node.parent_node_id, MapSet.put(seen, node.id))
        end
    end
  end

  defp delete_descendant_cards(_community, []), do: {:ok, nil}

  defp delete_descendant_cards(community, cards) do
    ids = Enum.map(cards, & &1.id)

    {count, _} =
      DocCoverCard
      |> where([card], card.community_id == ^community.id)
      |> where([card], card.collection_id == ^community.docs_collection_id)
      |> where([card], card.id in ^ids)
      |> Repo.delete_all()

    if count == length(ids) do
      {:ok, Enum.min_by(cards, & &1.index).index}
    else
      {:error, ErrorCat.custom("Doc Cover Cards changed during replacement.")}
    end
  end

  defp ensure_has_leaves([]) do
    {:error, ErrorCat.custom("Publish a doc before adding this group to cover.")}
  end

  defp ensure_has_leaves(_leaves), do: {:ok, :pass}

  defp place_cover_card(_community, _cover_card, nil), do: {:ok, :pass}

  defp place_cover_card(%Community{} = community, cover_card, replacement_index) do
    cards =
      DocCoverCard
      |> where([card], card.community_id == ^community.id)
      |> where([card], card.collection_id == ^community.docs_collection_id)
      |> order_by([card], asc: card.index, asc: card.id)
      |> Repo.all()
      |> Enum.reject(&(&1.id == cover_card.id))

    insert_index = max(0, min(replacement_index, length(cards)))
    {before, after_cards} = Enum.split(cards, insert_index)
    batch_reindex_groups(community, before ++ [cover_card] ++ after_cards)
  end

  defp cover_cards_by_id(%Community{} = community, ids) do
    DocCoverCard
    |> where([g], g.community_id == ^community.id)
    |> where([g], g.collection_id == ^community.docs_collection_id)
    |> where([g], g.id in ^ids)
    |> lock("FOR UPDATE")
    |> Repo.all()
    |> Map.new(&{to_string(&1.id), &1})
  end

  defp ordered_cover_cards(groups_by_id, %Community{} = community, ids) do
    ids
    |> Enum.reduce_while({:ok, []}, fn id, {:ok, acc} ->
      case cover_card_by_id(groups_by_id, community, id) do
        {:ok, group} -> {:cont, {:ok, [group | acc]}}
        error -> {:halt, error}
      end
    end)
    |> reverse_result()
  end

  defp cover_card_by_id(groups_by_id, %Community{} = community, id) do
    case Map.fetch(groups_by_id, to_string(id)) do
      {:ok, group} -> {:ok, group}
      :error -> find_cover(DocCoverCard, community, id: id)
    end
  end

  defp cover_items_by_id(%Community{} = community, %DocCoverCard{} = cover_card, ids) do
    DocCoverItem
    |> where([i], i.community_id == ^community.id)
    |> where([i], i.collection_id == ^community.docs_collection_id)
    |> where([i], i.cover_card_id == ^cover_card.id)
    |> where([i], i.id in ^ids)
    |> lock("FOR UPDATE")
    |> Repo.all()
    |> Map.new(&{to_string(&1.id), &1})
  end

  defp ordered_cover_items(items_by_id, %Community{} = community, %DocCoverCard{} = group, ids) do
    ids
    |> Enum.reduce_while({:ok, []}, fn id, {:ok, acc} ->
      case cover_item_by_id(items_by_id, community, group, id) do
        {:ok, item} -> {:cont, {:ok, [item | acc]}}
        error -> {:halt, error}
      end
    end)
    |> reverse_result()
  end

  defp cover_item_by_id(
         items_by_id,
         %Community{} = community,
         %DocCoverCard{} = cover_card,
         id
       ) do
    case Map.fetch(items_by_id, to_string(id)) do
      {:ok, item} ->
        {:ok, item}

      :error ->
        ORM.find_by(DocCoverItem,
          id: id,
          community_id: community.id,
          collection_id: community.docs_collection_id,
          cover_card_id: cover_card.id
        )
    end
  end

  # GraphQL IDs may arrive as integers or strings. Normalize them before checking
  # duplicates so equivalent values cannot target the same row twice in UPDATE FROM.
  defp validate_unique_ids(ids, message) do
    normalized_ids = Enum.map(ids, &to_string/1)

    if length(normalized_ids) == length(Enum.uniq(normalized_ids)) do
      {:ok, :pass}
    else
      {:error, ErrorCat.custom(message)}
    end
  end

  # Reindex helpers update one tenant-scoped collection in a single SQL statement.
  # The affected-row check below turns concurrent scope changes into a rollback.
  # Ecto API: https://hexdocs.pm/ecto/Ecto.Query.API.html#values/2 and
  # https://hexdocs.pm/ecto/Ecto.Repo.html#update_all/3.
  defp batch_reindex_groups(%Community{} = community, groups) do
    updates = reindex_values(groups)

    if updates == [] do
      {:ok, :pass}
    else
      query =
        from(cover_card in DocCoverCard,
          join: update in values(updates, %{id: :id, index: :integer}),
          on: update.id == cover_card.id,
          where: cover_card.community_id == ^community.id,
          where: cover_card.collection_id == ^community.docs_collection_id,
          update: [set: [index: update.index, updated_at: ^DateTime.utc_now(:second)]]
        )

      query
      |> Repo.update_all([])
      |> expect_reindexed_rows(length(updates), "Doc cover card order targets changed.")
    end
  end

  defp batch_reindex_items(
         %Community{} = community,
         %DocCoverCard{} = cover_card,
         items
       ) do
    updates = reindex_values(items)

    if updates == [] do
      {:ok, :pass}
    else
      query =
        from(cover_item in DocCoverItem,
          join: update in values(updates, %{id: :id, index: :integer}),
          on: update.id == cover_item.id,
          where: cover_item.community_id == ^community.id,
          where: cover_item.collection_id == ^community.docs_collection_id,
          where: cover_item.cover_card_id == ^cover_card.id,
          update: [set: [index: update.index, updated_at: ^DateTime.utc_now(:second)]]
        )

      query
      |> Repo.update_all([])
      |> expect_reindexed_rows(length(updates), "Doc cover item order targets changed.")
    end
  end

  defp batch_reindex_pinned_docs(%Community{} = community, pinned_docs) do
    updates = reindex_values(pinned_docs)

    if updates == [] do
      {:ok, :pass}
    else
      query =
        from(pinned_doc in DocCoverPinnedDoc,
          join: update in values(updates, %{id: :id, index: :integer}),
          on: update.id == pinned_doc.id,
          where: pinned_doc.community_id == ^community.id,
          where: pinned_doc.collection_id == ^community.docs_collection_id,
          update: [set: [index: update.index, updated_at: ^DateTime.utc_now(:second)]]
        )

      query
      |> Repo.update_all([])
      |> expect_reindexed_rows(length(updates), "Pinned doc order targets changed.")
    end
  end

  # Preserve caller order while building the typed values relation; indexes are
  # always contiguous and zero-based.
  defp reindex_values(records) do
    records
    |> Enum.with_index()
    |> Enum.map(fn {record, index} -> %{id: record.id, index: index} end)
  end

  # A successful batch must update every requested row. Anything less indicates
  # that the validated collection changed or escaped its tenant/group scope.
  defp expect_reindexed_rows({expected, _result}, expected, _message), do: {:ok, :pass}

  defp expect_reindexed_rows({_actual, _result}, _expected, message) do
    {:error, ErrorCat.custom(message)}
  end

  # The validation reducers prepend for linear accumulation; restore request order
  # before the records are converted into reindex columns.
  defp reverse_result({:ok, records}), do: {:ok, Enum.reverse(records)}
  defp reverse_result(error), do: error

  defp next_pinned_index(%Community{} = community) do
    DocCoverPinnedDoc
    |> where([i], i.community_id == ^community.id)
    |> where([i], i.collection_id == ^community.docs_collection_id)
    |> select([i], max(i.index))
    |> Repo.one()
    |> case do
      nil -> 0
      index -> index + 1
    end
  end
end
