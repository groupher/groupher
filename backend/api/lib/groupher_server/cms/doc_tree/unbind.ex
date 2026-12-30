defmodule GroupherServer.CMS.DocTree.Unbind do
  @moduledoc """
  显式结束已撤下的社区绑定。保留其他社区位置、公开选择、工作副本、回收记录及历史。

      双侧社区准入 -> 集合锁 -> Article 锁 -> 复核权限及引用
      -> 关闭原实例 -> 解除本地绑定 -> 范围失效
  """
  import Ecto.Query

  alias GroupherServer.{CMS, Passport, Repo}
  alias CMS.Articles.{BindingInstances, MutationLock}
  alias CMS.Articles.Commands.BindingSupport
  alias CMS.Docs.Collections
  alias CMS.DocTree.{Effects, Publish.SiteLock}
  alias CMS.Gate.Access.{Load, Policy}
  alias CMS.Gate.Scope.DocsContent

  alias CMS.Model.{
    ArticleBinding,
    ArticleBindingTrash,
    ArticlePublic,
    DocsPostPublishConflict,
    DocsPublishQueue,
    DocsQueueArticle,
    DocsQueueTreeChange,
    DocsTrashedArticle,
    DocsTreeNode
  }

  @doc "先按社区 ID 顺序取得 Gate 准入，避免双向解绑与镜像交叉持锁。"
  def admit(target, attrs, actor) do
    with {:ok, source} <- CMS.FrontDesk.community(attrs.source_community, mode: :internal),
         true <- source.id != target.id,
         {:ok, sites} <- admit_sites(source, target, actor),
         {:ok, source} <- Collections.target(sites[source.id], attrs.source_collection_id),
         {:ok, target} <- Collections.target(sites[target.id], target.docs_collection_id) do
      lock_and_authorize(source, target, attrs.article_id, actor)
    else
      false -> {:error, :invalid_docs_unbind}
      {:error, _} = error -> error
    end
  end

  defp admit_sites(source, target, actor) do
    [source, target]
    |> Enum.sort_by(& &1.id)
    |> Enum.reduce_while({:ok, %{}}, fn site, {:ok, sites} ->
      case CMS.Gate.check_in_transaction(actor, :docs_queue_write, site) do
        {:ok, canonical} -> {:cont, {:ok, Map.put(sites, site.id, canonical)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp lock_and_authorize(source, target, id, actor) do
    [first, second] = Enum.sort_by([source, target], & &1.id)

    with {:ok, :acquired} <- SiteLock.acquire(first),
         {:ok, :acquired} <- SiteLock.acquire(second),
         {:ok, :pass} <- MutationLock.admit([id], [source.id, target.id], :binding_write),
         {:ok, :pass} <- MutationLock.lock_article_rows([id]),
         {:ok, _} <-
           CMS.Gate.check_in_transaction(actor, :docs_queue_write, first),
         {:ok, _} <-
           CMS.Gate.check_in_transaction(actor, :docs_queue_write, second),
         {:ok, :pass} <- authorize(source, target, id, actor) do
      {:ok, {source, target}}
    end
  end

  @doc "在准入锁保护下校验原实例和本地引用，并解除绑定。"
  def run(source, target, attrs, operation_ref) do
    id = attrs.article_id

    with {:ok, :verified} <-
           BindingInstances.verify_community_bindings_in_transaction(source.id, [id]),
         {:ok, binding, instance} <- current_binding(target.id, id, attrs.binding_instance_id),
         {:ok, :pass} <- last_position_removed(target, id, instance.id),
         {:ok, _} <- CMS.Articles.CoAuthors.Effects.docs_visibility_changed([id], target.id),
         {:ok, {:closed, [_]}} <-
           BindingInstances.close_in_transaction([instance], operation_ref, :unbind),
         {:ok, _} <- CMS.Mentions.retire_binding_in_transaction(instance.id),
         {:ok, _} <- Repo.delete(binding),
         {:ok, :pass} <- BindingSupport.invalidate_scope(target, binding, :doc, operation_ref),
         {:ok, _} <-
           CMS.SearchArtiments.SourceJoint.binding(%{id: id, thread: :doc}, operation_ref),
         {:ok, :pass} <- Effects.enqueue_invalidation(target, operation_ref) do
      {:ok, source}
    else
      {:ok, {:replayed, _}} -> {:error, :binding_instance_closed}
      {:error, _} = error -> error
    end
  end

  @doc "回执重放复核现行权限和原来源，不对新实例执行写入。"
  def recheck(target, data, actor) do
    with {:ok, _} <- CMS.Gate.access_check(actor, :docs_queue_write, target),
         {:ok, source} <- CMS.FrontDesk.community(data["source_community_id"], mode: :internal),
         {:ok, source} <- CMS.Gate.access_check(actor, :docs_queue_write, source),
         {:ok, source} <- Collections.target(source, data["source_collection_id"]) do
      authorize(source, target, data["article_id"], actor)
    end
  end

  defp authorize(source, target, id, actor) do
    with {:ok, context} <- unmirror_context(source, actor),
         {:ok, _} <- unmirror_context(target, actor) do
      visible = DocsContent.query(actor, context, :preview)

      query =
        from(a in visible,
          join: node in DocsTreeNode,
          on: node.doc_id == a.id and node.community_id == ^source.id,
          join: head in ArticlePublic,
          on: head.article_id == a.id,
          where:
            a.id == ^id and node.collection_id == ^source.docs_collection_id and
              node.stage == :public and node.type == :page
        )

      if Repo.exists?(query), do: {:ok, :pass}, else: {:error, :invalid_docs_unbind}
    end
  end

  defp unmirror_context(site, actor) do
    with {:ok, context} <- Load.community_snapshot(actor, site),
         true <- allowed?(actor, context) do
      {:ok, context}
    else
      _ -> {:error, CMS.Gate.ErrorCat.permission_denied()}
    end
  end

  defp current_binding(community_id, article_id, expected) do
    query =
      from(b in ArticleBinding,
        where:
          b.community_id == ^community_id and b.article_id == ^article_id and b.thread == :doc,
        lock: "FOR UPDATE"
      )

    with %ArticleBinding{} = binding <- Repo.one(query),
         {:ok, [%{id: ^expected} = instance]} <-
           BindingInstances.resolve_active_scopes_in_transaction([binding]) do
      {:ok, binding, instance}
    else
      {:error, _} = error -> error
      _ -> {:error, :binding_scope_mismatch}
    end
  end

  @doc "同一快照内检查目标社区的目录写权限及 Doc 解绑权限。"
  def target_allowed?(actor, context) do
    Policy.community(actor, :docs_queue_write, context.community, context) == {:ok, :pass} and
      allowed?(actor, context)
  end

  defp allowed?(actor, context) do
    Passport.allowed?(
      actor,
      context.community_passport_scope,
      Passport.GateAction.article_unmirror(),
      :doc
    ) == {:ok, true}
  end

  defp last_position_removed(target, id, instance_id) do
    query = removable_members(target, [id])

    if Repo.exists?(from(d in query, where: d.binding_instance_id == ^instance_id)) do
      {:ok, :pass}
    else
      {:error, :docs_binding_in_use}
    end
  end

  @doc "按当前社区全部集合核对引用。读取投影与锁内写入共用同一条件。"
  def removable_members(target, ids) do
    from(d in DocsTrashedArticle,
      as: :trash_member,
      where:
        d.community_id == ^target.id and d.collection_id == ^target.docs_collection_id and
          d.article_id in ^ids,
      where:
        not exists(
          from(n in DocsTreeNode,
            where:
              n.community_id == ^target.id and n.doc_id == parent_as(:trash_member).article_id,
            select: 1
          )
        ),
      where:
        not exists(
          from(m in DocsQueueArticle,
            join: q in DocsPublishQueue,
            on: q.id == m.queue_id,
            where:
              q.community_id == ^target.id and
                m.article_id == parent_as(:trash_member).article_id,
            select: 1
          )
        ),
      where:
        not exists(
          from(c in DocsQueueTreeChange,
            where:
              c.community_id == ^target.id and
                fragment("?->>'doc_id' = ?::text", c.target, parent_as(:trash_member).article_id),
            select: 1
          )
        ),
      where:
        not exists(
          from(c in DocsPostPublishConflict,
            where:
              c.community_id == ^target.id and c.article_id == parent_as(:trash_member).article_id,
            select: 1
          )
        ),
      where:
        not exists(
          from(t in ArticleBindingTrash,
            where:
              t.community_id == ^target.id and t.article_id == parent_as(:trash_member).article_id,
            select: 1
          )
        )
    )
  end
end
