defmodule GroupherServer.CMS.DocTree.Publish.PublicTree do
  @moduledoc """
  Applies the verified Queue directory plan to the site's public node rows.

      admitted Release -> site lock -> verified public tree and Queue -> target public tree

  The enclosing Release owns Gate, Lifecycle, Release history, Queue consumption,
  effects, Receipt and rollback. Existing logical nodes keep their row identity.
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.DocTree.Publish.{Queue, TargetTree, TreeCodec, TreeOperations}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    Community,
    DocsPublishQueue,
    DocsQueueTreeChange,
    DocsTreeNode
  }

  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  @doc "Applies the complete Queue-derived public tree inside the caller-owned Release transaction."
  def apply(
        %Community{docs_collection_id: collection_id} = community,
        %DocsPublishQueue{} = queue,
        revision,
        plan
      )
      when is_binary(collection_id) and is_integer(revision) and revision >= 0 and
             is_map(plan) do
    with {:ok, queue} <- Queue.advance(community, queue, %{queue_revision: revision}, []),
         %{
           payload: %{
             "base_release_id" => base,
             "public_tree" => expected,
             "tree_operations" => operations
           },
           target: target
         } <- plan,
         true <- base == queue.public_release_id,
         rows <-
           Repo.all(
             from(n in DocsTreeNode,
               where:
                 n.community_id == ^community.id and
                   n.collection_id == ^community.docs_collection_id and n.stage == :public,
               order_by: n.node_id,
               lock: "FOR UPDATE"
             )
           ),
         {:ok, current} <- TargetTree.build(Enum.map(rows, &Map.take(&1, @fields)), []),
         true <- current == expected,
         changes <-
           Repo.all(
             from(c in DocsQueueTreeChange,
               where: c.queue_id == ^queue.id and c.collection_id == ^collection_id,
               order_by: c.node_id,
               lock: "FOR UPDATE"
             )
           ),
         {:ok, decoded} <- TreeCodec.decode_changes(changes),
         {:ok, computed} <- TreeOperations.plan(current, decoded),
         true <- computed.target == target and computed.operations == operations,
         {:ok, :pass} <- validate_pages(community, target),
         {:ok, :pass} <- persist(community, rows, target) do
      {:ok, %{nodes: target}}
    else
      false -> {:error, :docs_public_tree_conflict}
      {:error, _reason} = error -> error
      _ -> {:error, :invalid_docs_public_tree_plan}
    end
  end

  def apply(_, _, _, _), do: {:error, :invalid_docs_public_tree_plan}

  defp validate_pages(community, target) do
    pages = Enum.filter(target, &(&1.type == :page))
    ids = Enum.map(pages, & &1.doc_id)

    found =
      Repo.all(
        from(a in Article,
          join: b in ArticleBinding,
          on: b.article_id == a.id and b.community_id == ^community.id,
          join: p in ArticlePublic,
          on: p.article_id == a.id,
          where: a.id in ^ids and a.thread == :doc and b.thread == :doc,
          select: a.id
        )
      )
      |> MapSet.new()

    cond do
      MapSet.size(found) != length(ids) -> {:error, :docs_public_page_not_published}
      true -> {:ok, :pass}
    end
  end

  defp persist(community, rows, target) do
    targets = Map.new(target, &{&1.node_id, &1})
    changed = Enum.filter(rows, &(Map.get(targets, &1.node_id) != Map.take(&1, @fields)))

    with {:ok, :pass} <- stage(community, changed, rows, targets),
         {:ok, :pass} <- remove_deleted(community, changed, targets),
         current <-
           Repo.all(
             from(n in DocsTreeNode,
               where:
                 n.community_id == ^community.id and
                   n.collection_id == ^community.docs_collection_id and n.stage == :public
             )
           ),
         {:ok, :pass} <- save_target(community, target, Map.new(current, &{&1.node_id, &1})) do
      {:ok, :pass}
    end
  end

  defp stage(community, changed, all_rows, targets) do
    if length(changed) > 2_147_483_647 or Enum.any?(all_rows, &(&1.index < 0)) do
      {:error, :invalid_docs_tree_staging}
    else
      occupied = MapSet.new(all_rows, & &1.title)

      {rows, _} =
        Enum.map_reduce(Enum.with_index(changed, 1), occupied, fn {row, index}, names ->
          name = temporary_title(names)
          updates = staging_fields(row, targets[row.node_id], -index, name)
          values = Map.merge(Map.take(row, [:id, :type, :doc_id, :unlisted]), Map.new(updates))
          {values, MapSet.put(names, name)}
        end)

      stage_batch(community, rows)
    end
  end

  defp stage_batch(_, []), do: {:ok, :pass}

  defp stage_batch(community, rows) do
    types = %{
      id: :id,
      index: :integer,
      title: :string,
      type: DocsTreeNode.__schema__(:type, :type),
      doc_id: Ecto.UUID,
      unlisted: :boolean
    }

    query =
      from(n in DocsTreeNode,
        join: v in values(rows, types),
        on: v.id == n.id,
        where:
          n.community_id == ^community.id and n.collection_id == ^community.docs_collection_id and
            n.stage == :public,
        update: [
          set: [
            index: v.index,
            title: v.title,
            type: v.type,
            doc_id: v.doc_id,
            unlisted: v.unlisted
          ]
        ]
      )

    case Repo.update_all(query, []) do
      {count, nil} when count == length(rows) -> {:ok, :pass}
      _ -> {:error, :docs_public_tree_changed}
    end
  end

  defp staging_fields(
         %DocsTreeNode{type: :page, doc_id: old},
         %{type: :page, doc_id: new},
         index,
         title
       )
       when old != new do
    [index: index, title: title, type: :group, doc_id: nil, unlisted: false]
  end

  defp staging_fields(_row, _target, index, title), do: [index: index, title: title]

  defp temporary_title(names) do
    value = "__docs_release_" <> Ecto.UUID.generate()
    if MapSet.member?(names, value), do: temporary_title(names), else: value
  end

  defp remove_deleted(community, changed, targets) do
    ids = changed |> Enum.reject(&Map.has_key?(targets, &1.node_id)) |> Enum.map(& &1.id)

    query =
      from(n in DocsTreeNode,
        where:
          n.id in ^ids and n.community_id == ^community.id and
            n.collection_id == ^community.docs_collection_id and n.stage == :public
      )

    case Repo.delete_all(query) do
      {count, nil} when count == length(ids) -> {:ok, :pass}
      _ -> {:error, :docs_public_tree_changed}
    end
  end

  defp save_target(community, target, existing) do
    now = DateTime.utc_now(:second)

    scope = %{
      community_id: community.id,
      collection_id: community.docs_collection_id,
      stage: :public
    }

    changes =
      Enum.reduce_while(target, {:ok, []}, fn node, {:ok, rows} ->
        row = Map.get(existing, node.node_id) || %DocsTreeNode{}

        if Map.take(row, @fields) == node do
          {:cont, {:ok, rows}}
        else
          attrs = Map.merge(Map.take(node, @fields), scope)

          case row |> DocsTreeNode.changeset(attrs) |> Ecto.Changeset.apply_action(:insert) do
            {:ok, value} ->
              data =
                value
                |> Map.take(@fields ++ [:community_id, :collection_id, :stage])
                |> Map.put(:updated_at, now)
                |> Map.put(:inserted_at, row.inserted_at || now)

              data = if row.id, do: Map.put(data, :id, row.id), else: data
              {:cont, {:ok, [data | rows]}}

            {:error, _} = error ->
              {:halt, error}
          end
        end
      end)

    with {:ok, rows} <- changes do
      {updates, inserts} = Enum.split_with(Enum.reverse(rows), &Map.has_key?(&1, :id))

      with {:ok, :pass} <- write_batch(inserts, []) do
        write_batch(updates,
          conflict_target: [:id],
          on_conflict: {:replace, @fields ++ [:updated_at]}
        )
      end
    end
  end

  defp write_batch([], _), do: {:ok, :pass}

  defp write_batch(rows, opts) do
    rows
    |> Enum.chunk_every(500)
    |> Enum.reduce_while({:ok, :pass}, fn batch, _ ->
      case Repo.insert_all(DocsTreeNode, batch, opts) do
        {count, _} when count == length(batch) -> {:cont, {:ok, :pass}}
        _ -> {:halt, {:error, :docs_public_tree_changed}}
      end
    end)
  end
end
