defmodule GroupherServer.CMS.DocTree.Publish.Affected do
  @moduledoc """
  Determines and locks the Doc identities affected by a complete Queue plan.

    The caller holds the site lock and must take content and Lifecycle locks later.

      QueueRelease -> Affected -> locked Article identities for the release
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.MutationLock
  alias CMS.DocTree.Publish.{TargetTree, TreeCodec, TreeOperations}
  alias CMS.Model.{Article, ArticleBinding, Community, DocsCollection, DocsTreeNode}

  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  @doc "Locks affected Articles in stable order, including pages below changed parents."
  def lock(%Community{docs_collection_id: collection_id} = community, ids, changes)
      when is_binary(collection_id) do
    public =
      Repo.all(
        from(n in DocsTreeNode,
          where:
            n.community_id == ^community.id and
              n.collection_id == ^community.docs_collection_id and n.stage == :public,
          order_by: n.node_id,
          lock: "FOR SHARE"
        )
      )
      |> Enum.map(&Map.take(&1, @fields))

    with true <- Enum.all?(changes, &match?(%{collection_id: ^collection_id}, &1)),
         {:ok, public} <- TargetTree.build(public, []),
         {:ok, decoded} <- TreeCodec.decode_changes(changes),
         {:ok, plan} <- TreeOperations.plan(public, decoded) do
      previous = public |> Enum.filter(&(&1.type == :page)) |> MapSet.new(& &1.doc_id)
      target = plan.target |> Enum.filter(&(&1.type == :page)) |> MapSet.new(& &1.doc_id)
      deleted = MapSet.difference(previous, target) |> MapSet.to_list() |> Enum.sort()
      changed_nodes = MapSet.new(decoded, & &1.node_id)

      affected =
        (ids ++
           deleted ++
           pages_affected(public, changed_nodes) ++
           pages_affected(plan.target, changed_nodes))
        |> Enum.uniq()
        |> Enum.sort()

      with {:ok, :pass} <- MutationLock.admit(affected, [community.id], :exclusive) do
        verify(affected, deleted, community.id)
      end
    else
      false -> {:error, :invalid_docs_collection}
      {:error, _} = error -> error
    end
  end

  def lock(_, _, _), do: {:error, :invalid_docs_collection}

  @doc "调用方已锁定文章。统计其他集合仍有有效绑定的正式公开页面。"
  def published_elsewhere(%Community{docs_collection_id: id}, []) when is_binary(id) do
    {:ok, MapSet.new()}
  end

  def published_elsewhere(%Community{docs_collection_id: collection_id}, ids)
      when is_binary(collection_id) do
    shared =
      Repo.all(
        from(n in DocsTreeNode,
          join: collection in DocsCollection,
          on: collection.id == n.collection_id and collection.community_id == n.community_id,
          join: b in ArticleBinding,
          on: b.article_id == n.doc_id and b.community_id == n.community_id,
          where:
            n.doc_id in ^ids and n.collection_id != ^collection_id and n.stage == :public and
              n.type == :page and b.thread == :doc and is_nil(collection.archived_at),
          distinct: true,
          select: n.doc_id
        )
      )

    {:ok, MapSet.new(shared)}
  end

  def published_elsewhere(_, _), do: {:error, :invalid_docs_collection}

  defp verify(affected, deleted, community_id) do
    locked =
      Repo.all(from(a in Article, where: a.id in ^affected, order_by: a.id, lock: "FOR UPDATE"))

    bindings =
      Repo.all(
        from(b in ArticleBinding,
          where: b.article_id in ^affected and b.community_id == ^community_id,
          order_by: b.article_id
        )
      )

    cond do
      length(locked) != length(affected) or Enum.any?(locked, &(&1.thread != :doc)) ->
        {:error, :invalid_doc_identity}

      length(bindings) != length(affected) or Enum.any?(bindings, &(&1.thread != :doc)) ->
        {:error, :invalid_doc_binding}

      true ->
        {:ok,
         %{
           deleted: deleted,
           article_ids: affected,
           articles: Map.new(locked, &{&1.id, &1}),
           bindings: Map.new(bindings, &{&1.article_id, &1})
         }}
    end
  end

  defp pages_affected(nodes, changed_nodes) do
    by_id = Map.new(nodes, &{&1.node_id, &1})

    nodes
    |> Enum.filter(&(&1.type == :page and changed_ancestor?(&1, by_id, changed_nodes)))
    |> Enum.map(& &1.doc_id)
  end

  defp changed_ancestor?(node, by_id, changed_nodes) do
    cond do
      MapSet.member?(changed_nodes, node.node_id) -> true
      is_nil(node.parent_node_id) -> false
      true -> changed_ancestor?(Map.fetch!(by_id, node.parent_node_id), by_id, changed_nodes)
    end
  end
end
