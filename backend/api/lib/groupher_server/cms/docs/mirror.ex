defmodule GroupherServer.CMS.Docs.Mirror do
  @moduledoc """
  镜像命令在同一事务内校验两侧权限、锁定集合和文章、复用或建立社区绑定，
  并将目标页面及缺失的父目录加入队列。发布命令负责受众确认和实际公开。

      双侧授权 -> 集合与文章锁 -> 核对源公开位置 -> 社区绑定与编号
      -> 目标草稿目录 -> 队列目录变更 -> 缓存失效
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Passport, Repo}
  alias CMS.Articles.{BindingInstances, MutationLock, Numbering}
  alias CMS.DocTree.{Effects, WorkspacePersist}
  alias CMS.DocTree.Publish.{Queue, SiteLock, TargetTree, TreeCodec, TreeOrder}
  alias CMS.DocTree.Publish.Queue.Dependencies
  alias CMS.Docs.Collections
  alias CMS.Gate.{Access.Load, Scope.DocsContent}
  alias CMS.Model.{ArticleBinding, ArticleLifecycle, ArticlePublic, ArticlePublicBody}
  alias CMS.Model.{DocsQueueTreeChange, DocsTreeNode}

  @fields ~w(node_id type parent_node_id index title href doc_id marker badge hidden unlisted)a

  @doc "按社区 ID 顺序取得写入准入，再核对源社区的 Doc 镜像授权。"
  def admit(target, attrs, actor) do
    with {:ok, source} <- CMS.FrontDesk.community(attrs.source_community, mode: :internal),
         {:ok, communities} <- admit_communities([source, target], actor),
         {:ok, source} <- Collections.target(communities[source.id], attrs.source_collection_id),
         {:ok, target} <- Collections.target(communities[target.id], target.docs_collection_id),
         {:ok, context} <- source_context(source, actor) do
      {:ok, {source, target, context}}
    end
  end

  defp admit_communities(communities, actor) do
    communities
    |> Enum.uniq_by(& &1.id)
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce_while({:ok, %{}}, fn community, {:ok, authorized} ->
      case CMS.Gate.check_in_transaction(actor, :docs_queue_write, community) do
        {:ok, canonical} -> {:cont, {:ok, Map.put(authorized, canonical.id, canonical)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp source_context(source, actor) do
    with {:ok, context} <- Load.community_snapshot(actor, source),
         {:ok, true} <-
           Passport.allowed?(
             actor,
             context.community_passport_scope,
             Passport.GateAction.article_mirror(),
             :doc
           ) do
      {:ok, context}
    else
      _ -> {:error, CMS.Gate.ErrorCat.permission_denied()}
    end
  end

  @doc "重放时只复核原社区、集合及文章的现行授权，不改变队列。"
  def recheck(target, data, actor) do
    with {:ok, _} <- CMS.Gate.access_check(actor, :docs_queue_write, target),
         {:ok, source} <- CMS.FrontDesk.community(data["source_community_id"], mode: :internal),
         {:ok, source} <- CMS.Gate.access_check(actor, :docs_queue_write, source),
         {:ok, source} <- Collections.target(source, data["source_collection_id"]),
         {:ok, context} <- source_context(source, actor),
         {:ok, _} <- source_page(source, context, data["article_id"], actor) do
      {:ok, :pass}
    end
  end

  @doc "在调用方持有回执事务时建立镜像。"
  def run(source, target, context, revision, attrs, actor, operation_ref) do
    id = attrs.article_id

    with {:ok, :pass} <- lock_sites(source, target),
         {:ok, queue} <- Queue.lock_or_create(target),
         {:ok, queue} <- Queue.advance(target, queue, %{tree_lock_version: revision}, []),
         {:ok, :pass} <- MutationLock.admit([id], [source.id, target.id], :binding_write),
         {:ok, :pass} <- MutationLock.lock_article_rows([id]),
         {:ok, title} <- source_page(source, context, id, actor),
         {:ok, :verified} <-
           BindingInstances.verify_community_bindings_in_transaction(source.id, [id]),
         {:ok, tree} <- plan(target, queue, id, title, attrs.parent_node_id),
         {:ok, _} <- ensure_binding(target.id, id, operation_ref),
         {:ok, :pass} <- WorkspacePersist.save(target, tree.rows, tree.changed),
         {:ok, queue} <-
           Queue.advance(
             target,
             queue,
             %{tree_lock_version: revision},
             [:tree_lock_version],
             operation_ref
           ),
         {:ok, _} <-
           Queue.reconcile_tree(
             target,
             queue,
             queue.queue_revision,
             tree.public,
             tree.queued,
             actor,
             operation_ref
           ),
         {:ok, :pass} <- Effects.enqueue_invalidation(target, operation_ref) do
      {:ok,
       %{
         source_community_id: source.id,
         article_id: id,
         node_id: tree.node_id,
         tree_revision: queue.tree_lock_version
       }}
    end
  end

  defp lock_sites(source, target) do
    [source, target]
    |> Enum.uniq_by(& &1.docs_collection_id)
    |> Enum.sort_by(&{&1.id, &1.docs_collection_id})
    |> Enum.reduce_while({:ok, :pass}, fn site, _ ->
      case SiteLock.acquire(site) do
        {:ok, :acquired} -> {:cont, {:ok, :pass}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp source_page(source, context, id, actor) do
    visible = DocsContent.query(actor, context, :preview)

    query =
      from(article in visible,
        join: lifecycle in ArticleLifecycle,
        on: lifecycle.article_id == article.id and lifecycle.state == :published,
        join: head in ArticlePublic,
        on: head.article_id == article.id,
        join: body in ArticlePublicBody,
        on: body.article_id == head.article_id and body.snapshot_id == head.snapshot_id,
        join: node in DocsTreeNode,
        on: node.doc_id == article.id and node.community_id == ^source.id,
        where:
          article.id == ^id and node.collection_id == ^source.docs_collection_id and
            node.stage == :public and node.type == :page,
        select: node.title
      )

    case Repo.one(query) do
      nil -> {:error, :invalid_docs_mirror}
      title -> {:ok, title}
    end
  end

  defp ensure_binding(community_id, article_id, operation_ref) do
    attrs = %{community_id: community_id, article_id: article_id}

    case Repo.get_by(ArticleBinding, attrs) do
      nil ->
        with {:ok, binding} <- Repo.insert(ArticleBinding.changeset(%ArticleBinding{}, attrs)),
             {:ok, _} <- BindingInstances.open_in_transaction(binding, operation_ref) do
          Numbering.assign_binding_inner_id(binding)
        end

      %ArticleBinding{thread: :doc} = binding ->
        with {:ok, [_]} <- BindingInstances.resolve_active_scopes_in_transaction([binding]) do
          Numbering.assign_binding_inner_id(binding)
        end

      _ ->
        {:error, :invalid_docs_mirror}
    end
  end

  defp plan(target, queue, id, title, parent) do
    rows = WorkspacePersist.lock_nodes(target)
    draft = Enum.map(rows, &Map.take(&1, @fields))

    public =
      Repo.all(
        from(n in DocsTreeNode,
          where:
            n.community_id == ^target.id and n.collection_id == ^target.docs_collection_id and
              n.stage == :public,
          order_by: n.node_id,
          lock: "FOR SHARE"
        )
      )
      |> Enum.map(&Map.take(&1, @fields))

    changes =
      Repo.all(
        from(c in DocsQueueTreeChange,
          where: c.queue_id == ^queue.id and c.collection_id == ^queue.collection_id,
          order_by: c.node_id,
          lock: "FOR UPDATE"
        )
      )

    node = %{
      node_id: Ecto.UUID.generate(),
      parent_node_id: parent,
      type: :page,
      doc_id: id,
      title: title,
      index: 0,
      href: nil,
      marker: nil,
      badge: nil,
      hidden: false,
      unlisted: false
    }

    with {:ok, decoded} <- TreeCodec.decode_changes(changes),
         {:ok, current} <- TargetTree.build(public, decoded),
         false <- Enum.any?(draft ++ public ++ current, &(&1.type == :page and &1.doc_id == id)),
         {:ok, inserted} <- TreeOrder.insert(draft, node, length(draft)),
         {:ok, queued} <- Dependencies.target(public, inserted.target, current, [id]) do
      {:ok,
       %{
         node_id: node.node_id,
         rows: rows,
         changed: inserted.changed,
         public: public,
         queued: queued
       }}
    else
      true -> {:error, :docs_mirror_already_exists}
      {:error, _} = error -> error
    end
  end
end
