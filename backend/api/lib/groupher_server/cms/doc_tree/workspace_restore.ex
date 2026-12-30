defmodule GroupherServer.CMS.DocTree.WorkspaceRestore do
  @moduledoc """
  Restores a complete Docs Trash action under the caller's site lock.

    Before deletion is released the saved Queue tree is reinstated. After a
    release only the working tree returns; content must be enqueued again.

  命令先通过站点的 manage_docs Gate。根据加锁后的工作区计算受影响的页面，
  再统一为待恢复和现有页面获取 Article admission，最后执行会取得行锁的
  Doc Gate。这样各页面按同一顺序加锁，写入之前仍逐一核验权限。

      RestoreWorkspaceNode command -> WorkspaceRestore -> draft and Queue tree
  """
  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.DocTree.Publish.{Queue, TargetTree, TreeCodec, TreeOrder}
  alias CMS.DocTree.{Publish.Queue.Dependencies, WorkspacePersist}
  alias CMS.Model.{Article, ArticleLifecycle, ArticlePublic, Community, DocsPublishQueue}

  alias CMS.Model.{
    DocsQueueTreeChange,
    DocsTreeNode,
    DocsTrashedArticle,
    DocsTrashedTreeNode,
    TrashAction
  }

  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  @doc "Restores all nodes and Doc members of one Trash action, or rolls back completely."
  def run(
        %Community{} = community,
        %DocsPublishQueue{} = queue,
        tree_revision,
        queue_revision,
        action_id,
        target_parent,
        target_index,
        %User{} = actor,
        operation_ref
      )
      when is_integer(tree_revision) and tree_revision >= 0 and is_integer(queue_revision) and
             queue_revision >= 0 and is_binary(action_id) and
             (is_nil(target_parent) or is_binary(target_parent) or
                target_parent == :restore_original) and
             (is_nil(target_index) or (is_integer(target_index) and target_index >= 0)) and
             (is_nil(target_index) or target_parent != :restore_original) do
    with {:ok, action_id} <- Ecto.UUID.cast(action_id),
         {:ok, queue} <-
           Queue.advance(
             community,
             queue,
             %{tree_lock_version: tree_revision, queue_revision: queue_revision},
             []
           ),
         %TrashAction{} = action <-
           Repo.one(
             from(a in TrashAction,
               where:
                 a.hash_id == ^action_id and a.community_id == ^community.id and
                   a.root_type == "doc_tree_node",
               lock: "FOR UPDATE"
             )
           ),
         entries <-
           Repo.all(
             from(n in DocsTrashedTreeNode,
               where:
                 n.trash_action_id == ^action.id and n.community_id == ^community.id and
                   n.collection_id == ^community.docs_collection_id,
               order_by: n.node_id,
               lock: "FOR UPDATE"
             )
           ),
         docs <-
           Repo.all(
             from(d in DocsTrashedArticle,
               where:
                 d.trash_action_id == ^action.id and d.community_id == ^community.id and
                   d.collection_id == ^community.docs_collection_id,
               order_by: d.article_id,
               lock: "FOR UPDATE"
             )
           ),
         true <- entries != [],
         rows when is_list(rows) <- WorkspacePersist.lock_nodes(community),
         draft <- Enum.map(rows, &Map.take(&1, @fields)),
         {:ok, saved_draft} <- decode(entries, :draft_snapshot),
         {:ok, saved_queue} <- decode(entries, :queue_snapshot),
         {:ok, :pass} <- validate_entries(action, entries, docs, saved_draft, saved_queue),
         {:ok, saved_draft} <- relocate(saved_draft, action.root_ref, target_parent, target_index),
         public <- nodes(community, :public),
         {:ok, changes} <- changes(queue) |> TreeCodec.decode_changes(),
         {:ok, current} <- TargetTree.build(public, changes),
         wanted <- queued_restore(saved_queue, public),
         {:ok, wanted} <- relocate(wanted, action.root_ref, target_parent, target_index),
         {:ok, :pass} <-
           validate_restore_target(
             action.root_ref,
             target_parent,
             draft ++ saved_draft,
             saved_draft,
             changes
           ),
         {:ok, target_draft} <- insert_nodes(draft, saved_draft),
         {:ok, prepared} <-
           prepare_parent(public, target_draft, current, wanted, action.root_ref, target_parent),
         {:ok, target_queue} <- insert_nodes(prepared, wanted),
         {:ok, :pass} <- authorize_queue(community, current != target_queue, actor),
         restored_ids <- Enum.map(docs, & &1.article_id),
         affected <-
           (changed_pages(draft, target_draft) ++ changed_pages(current, target_queue))
           |> Enum.uniq()
           |> Kernel.--(restored_ids)
           |> Enum.sort(),
         {:ok, :pass} <-
           CMS.Articles.MutationLock.admit(restored_ids ++ affected, [community.id], :exclusive),
         {:ok, :verified} <- CMS.Docs.Trash.verify_instances(community, docs),
         {:ok, :pass} <- authorize(community, docs, actor),
         {:ok, :pass} <- authorize_survivors(community, affected, actor),
         {:ok, :pass} <- restore_lifecycles(community, docs),
         {:ok, _} <-
           CMS.Articles.CoAuthors.Effects.docs_visibility_changed(restored_ids, community.id),
         {:ok, :pass} <- save_workspace(community, rows, draft, target_draft),
         {:ok, queue} <-
           Queue.advance(
             community,
             queue,
             %{tree_lock_version: tree_revision},
             [
               :tree_lock_version
             ],
             operation_ref
           ),
         {:ok, queue} <-
           reconcile(community, queue, public, current, target_queue, actor, operation_ref),
         {:ok, :pass} <- remove_trash(community, action, entries, docs),
         {:ok, _} <-
           CMS.DocTree.Effects.recheck_comment_notices(community, restored_ids, operation_ref) do
      {:ok,
       %{
         tree_revision: queue.tree_lock_version,
         queue_revision: queue.queue_revision,
         node_id: action.root_ref
       }}
    else
      nil -> {:error, :trash_action_not_found}
      false -> {:error, :invalid_trash_action}
      :error -> {:error, :invalid_trash_action}
      {:error, _} = error -> error
    end
  end

  def run(_, _, _, _, _, _, _, _, _), do: {:error, :invalid_tree_input}

  defp relocate(nodes, _root_id, :restore_original, nil), do: {:ok, nodes}

  defp relocate(nodes, root_id, parent, index) do
    case Enum.find(nodes, &(&1.node_id == root_id)) do
      nil ->
        {:ok, nodes}

      %{type: :tab} ->
        {:error, :invalid_restore_parent}

      root ->
        replacement = %{root | parent_node_id: parent, index: index || root.index}

        {:ok,
         Enum.map(nodes, fn node -> if node.node_id == root_id, do: replacement, else: node end)}
    end
  end

  defp prepare_parent(_public, _draft, current, _wanted, _root, parent)
       when parent in [nil, :restore_original] do
    {:ok, current}
  end

  defp prepare_parent(public, draft, current, wanted, root, parent) do
    if Enum.any?(wanted, &(&1.node_id == root)) do
      Dependencies.ensure_parent(public, draft, current, parent)
    else
      {:ok, current}
    end
  end

  defp validate_restore_target(root_id, target_parent, draft, restored, changes) do
    root = Enum.find(restored, &(&1.node_id == root_id))

    parent =
      if target_parent == :restore_original do
        root && root.parent_node_id
      else
        target_parent
      end

    restored_ids = MapSet.new(restored, & &1.node_id)
    draft_by_id = Map.new(draft, &{&1.node_id, &1})

    pending_delete_ids =
      changes
      |> Enum.filter(&(&1.change_type == :delete))
      |> MapSet.new(& &1.node_id)

    cond do
      is_nil(root) ->
        {:error, :invalid_trash_action}

      MapSet.member?(restored_ids, parent) ->
        {:error, :invalid_restore_parent}

      Enum.any?(
        ancestor_ids(parent, draft_by_id, MapSet.new()),
        &MapSet.member?(pending_delete_ids, &1)
      ) ->
        {:error, :invalid_restore_parent}

      true ->
        {:ok, :pass}
    end
  end

  defp ancestor_ids(nil, _nodes, _seen), do: []

  defp ancestor_ids(id, nodes, seen) do
    if MapSet.member?(seen, id) do
      [id]
    else
      parent = Map.get(nodes, id)
      [id | ancestor_ids(parent && parent.parent_node_id, nodes, MapSet.put(seen, id))]
    end
  end

  defp authorize(community, docs, actor) do
    ids = Enum.map(docs, & &1.article_id)

    articles =
      Repo.all(from(a in Article, where: a.id in ^ids, order_by: a.id))

    if length(articles) != length(ids) do
      {:error, :invalid_doc_identity}
    else
      Enum.reduce_while(articles, {:ok, :pass}, fn article, _ ->
        case CMS.Gate.Access.Check.with_authorized_article_binding(
               actor,
               :restore,
               {community, article},
               fn _ -> {:ok, :pass} end
             ) do
          {:ok, :pass} -> {:cont, {:ok, :pass}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp validate_entries(action, entries, docs, draft, queued) do
    by_id = Map.new(entries, &{&1.node_id, &1})

    content_ids =
      draft |> Enum.filter(&(&1.type == :page)) |> Enum.map(& &1.doc_id) |> Enum.sort()

    doc_ids = docs |> Enum.map(& &1.article_id) |> Enum.sort()

    valid_nodes =
      Enum.all?(draft ++ queued, fn node ->
        case by_id[node.node_id] do
          %DocsTrashedTreeNode{type: type, doc_id: doc_id} ->
            node.type == type and node.doc_id == doc_id

          _ ->
            false
        end
      end)

    if Enum.any?(draft, &(&1.node_id == action.root_ref)) and content_ids == doc_ids and
         valid_nodes do
      {:ok, :pass}
    else
      {:error, :invalid_trash_action}
    end
  end

  defp changed_pages(before, after_nodes) do
    prior = Map.new(before, &{&1.node_id, &1})
    changed = after_nodes |> Enum.filter(&(prior[&1.node_id] != &1)) |> MapSet.new(& &1.node_id)
    selected = descendants(after_nodes, changed)

    after_nodes
    |> Enum.filter(&(&1.type == :page and MapSet.member?(selected, &1.node_id)))
    |> Enum.map(& &1.doc_id)
  end

  defp descendants(nodes, ids) do
    next =
      Enum.reduce(nodes, ids, fn node, acc ->
        if MapSet.member?(ids, node.parent_node_id), do: MapSet.put(acc, node.node_id), else: acc
      end)

    if MapSet.equal?(ids, next), do: ids, else: descendants(nodes, next)
  end

  defp authorize_survivors(community, ids, actor) do
    articles =
      Repo.all(from(a in Article, where: a.id in ^ids, order_by: a.id))

    if length(articles) != length(ids) do
      {:error, :invalid_doc_identity}
    else
      Enum.reduce_while(articles, {:ok, :pass}, fn article, _ ->
        case CMS.Gate.Access.Check.with_authorized_article_binding(
               actor,
               :edit,
               {community, article},
               fn _ -> {:ok, :pass} end
             ) do
          {:ok, :pass} -> {:cont, {:ok, :pass}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end
  end

  defp decode(entries, field) do
    entries
    |> Enum.flat_map(fn entry ->
      case Map.get(entry, field) do
        nil ->
          []

        %{"node_id" => id} = snapshot when id == entry.node_id ->
          [%{node_id: id, change_type: :upsert, target: Map.delete(snapshot, "node_id")}]

        _ ->
          [%{node_id: entry.node_id, change_type: :invalid, target: nil}]
      end
    end)
    |> TreeCodec.decode_changes()
    |> case do
      {:ok, changes} -> {:ok, Enum.map(changes, &Map.put(&1.target, :node_id, &1.node_id))}
      {:error, _} = error -> error
    end
  end

  defp insert_nodes(nodes, []), do: {:ok, nodes}

  defp insert_nodes(nodes, pending) do
    by_id = Map.new(nodes, &{&1.node_id, &1})

    case Enum.find(Enum.sort_by(pending, &{&1.index, &1.node_id}), fn node ->
           is_nil(node.parent_node_id) or Map.has_key?(by_id, node.parent_node_id)
         end) do
      nil ->
        {:error, CMS.ErrorCat.docs_restore_parent_missing()}

      node ->
        with nil <- Map.get(by_id, node.node_id),
             {:ok, %{target: target}} <- TreeOrder.insert(nodes, node, node.index) do
          insert_nodes(target, List.delete(pending, node))
        else
          %{} -> {:error, :restore_node_conflict}
          {:error, _} = error -> error
        end
    end
  end

  defp queued_restore(saved, public) do
    public_ids = MapSet.new(public, & &1.node_id)

    if Enum.any?(saved, &MapSet.member?(public_ids, &1.node_id)) do
      saved
      |> Enum.reject(&(&1.type == :page and not MapSet.member?(public_ids, &1.node_id)))
      |> prune_empty_private(public_ids)
    else
      []
    end
  end

  defp prune_empty_private(nodes, public_ids) do
    parents =
      nodes
      |> Enum.filter(&(&1.type in [:group, :tab] and not MapSet.member?(public_ids, &1.node_id)))
      |> Map.new(&{&1.node_id, &1.parent_node_id})

    child_counts = Enum.frequencies_by(nodes, & &1.parent_node_id)
    leaves = Enum.reject(Map.keys(parents), &Map.has_key?(child_counts, &1))
    removed = prune_leaves(leaves, parents, child_counts, MapSet.new())
    Enum.reject(nodes, &MapSet.member?(removed, &1.node_id))
  end

  defp prune_leaves([], _parents, _child_counts, removed), do: removed

  defp prune_leaves([id | rest], parents, child_counts, removed) do
    parent = Map.fetch!(parents, id)
    remaining = Map.fetch!(child_counts, parent) - 1
    child_counts = Map.put(child_counts, parent, remaining)
    pending = if remaining == 0 and Map.has_key?(parents, parent), do: [parent | rest], else: rest
    prune_leaves(pending, parents, child_counts, MapSet.put(removed, id))
  end

  defp authorize_queue(_community, false, _actor), do: {:ok, :pass}

  defp authorize_queue(community, true, actor) do
    with {:ok, _} <- CMS.Gate.Access.Check.community(actor, :docs_queue_write, community) do
      {:ok, :pass}
    end
  end

  # 只恢复当前集合的位置。其他位置仍公开时保留全局状态，最后一个位置
  # 已撤下时才将已删除的文章恢复为草稿，公开版本仍须通过发布命令选择。
  defp restore_lifecycles(_community, docs) do
    Enum.reduce_while(docs, {:ok, :pass}, fn doc, _ ->
      lifecycle =
        Repo.one(
          from(l in ArticleLifecycle,
            where: l.article_id == ^doc.article_id,
            lock: "FOR UPDATE"
          )
        )

      public? = Repo.exists?(from(p in ArticlePublic, where: p.article_id == ^doc.article_id))

      result =
        case {lifecycle, public?} do
          {%ArticleLifecycle{state: :deleted} = item, false} ->
            CMS.Articles.Lifecycle.transition(item, :draft)

          {%ArticleLifecycle{state: :draft} = item, false} ->
            {:ok, item}

          {%ArticleLifecycle{state: state} = item, true} when state in [:published, :archived] ->
            {:ok, item}

          _ ->
            {:error, :invalid_doc_lifecycle}
        end

      case result do
        {:ok, _} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp save_workspace(community, rows, before, target) do
    previous = Map.new(before, &{&1.node_id, &1})
    WorkspacePersist.save(community, rows, Enum.filter(target, &(previous[&1.node_id] != &1)))
  end

  defp reconcile(_community, queue, _public, same, same, _actor, _operation_ref), do: {:ok, queue}

  defp reconcile(community, queue, public, _current, target, actor, operation_ref) do
    with {:ok, result} <-
           Queue.reconcile_tree(
             community,
             queue,
             queue.queue_revision,
             public,
             target,
             actor,
             operation_ref
           ) do
      {:ok, result.queue}
    end
  end

  defp remove_trash(community, action, entries, docs) do
    {nodes_count, _} =
      Repo.delete_all(
        from(n in DocsTrashedTreeNode,
          where:
            n.trash_action_id == ^action.id and n.community_id == ^community.id and
              n.collection_id == ^community.docs_collection_id
        )
      )

    {docs_count, _} =
      Repo.delete_all(
        from(d in DocsTrashedArticle,
          where:
            d.trash_action_id == ^action.id and d.community_id == ^community.id and
              d.collection_id == ^community.docs_collection_id
        )
      )

    if nodes_count == length(entries) and docs_count == length(docs) do
      with {:ok, _} <- Repo.delete(action), do: {:ok, :pass}
    else
      {:error, :trash_action_changed}
    end
  end

  defp nodes(community, stage) do
    Repo.all(
      from(n in DocsTreeNode,
        where:
          n.community_id == ^community.id and n.collection_id == ^community.docs_collection_id and
            n.stage == ^stage,
        order_by: n.node_id,
        lock: "FOR SHARE"
      )
    )
    |> Enum.map(&Map.take(&1, @fields))
  end

  defp changes(queue) do
    Repo.all(
      from(c in DocsQueueTreeChange,
        where: c.queue_id == ^queue.id and c.collection_id == ^queue.collection_id,
        order_by: c.node_id,
        lock: "FOR UPDATE"
      )
    )
  end
end
