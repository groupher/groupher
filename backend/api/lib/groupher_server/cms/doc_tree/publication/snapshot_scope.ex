defmodule GroupherServer.CMS.DocTree.Publication.SnapshotScope do
  @moduledoc """
  在已授权的集合内核对文章位置和快照来源。队列候选通过队列预览读取。
  副本清理后，只接受仍有公开记录或默认副本历史事件证明的版本。

      Gate -> SnapshotScope -> history / restore
  """

  import Ecto.Query

  alias GroupherServer.CMS
  alias CMS.Gate.Scope.DocsContent

  alias CMS.Model.{
    ArticleEvent,
    ArticlePublic,
    ArticleSnapshot,
    ArticleWorkingCopy,
    DocsPublishQueue,
    DocsQueueArticle,
    DocsRelease,
    DocsReleaseArticle,
    DocsTreeNode
  }

  @doc "集合内的正式位置、队列成员及已封存历史均须通过文章可见性检查。"
  def articles(site, actor, context, mode) do
    positions =
      from(n in DocsTreeNode,
        where:
          n.community_id == ^site.id and n.collection_id == ^site.docs_collection_id and
            n.type == :page,
        select: n.doc_id
      )

    queued =
      from(m in DocsQueueArticle,
        join: q in DocsPublishQueue,
        on: q.id == m.queue_id,
        where: q.community_id == ^site.id and q.collection_id == ^site.docs_collection_id,
        select: m.article_id
      )

    history =
      from(m in DocsReleaseArticle,
        join: r in DocsRelease,
        on: r.id == m.release_id,
        where:
          r.community_id == ^site.id and r.collection_id == ^site.docs_collection_id and r.sealed,
        select: m.article_id
      )

    from(a in DocsContent.query(actor, context, mode),
      where: a.id in subquery(positions) or a.id in subquery(queued) or a.id in subquery(history),
      select: a.id
    )
  end

  @doc "历史列表、单项读取、恢复和回执重放共用同一快照范围。"
  def query(site, actor, context, article_id) do
    allowed = articles(site, actor, context, :history)

    published =
      from(m in DocsReleaseArticle,
        join: r in DocsRelease,
        on: r.id == m.release_id,
        where: r.sealed and m.action == :publish and m.article_id == ^article_id,
        select: m.snapshot_id
      )

    current =
      from(p in ArticlePublic, where: p.article_id == ^article_id, select: p.snapshot_id)

    defaults =
      from(w in ArticleWorkingCopy,
        where:
          w.article_id == ^article_id and w.scope_type == :default and w.scope_id == ^article_id,
        select: w.id
      )

    # Doc 的通用编辑事件只由默认副本保存产生，队列保存不写 ArticleEvent。
    edits =
      from(e in ArticleEvent,
        where: e.article_id == ^article_id and e.type == :edit,
        select: e.working_copy_id
      )

    from(s in ArticleSnapshot,
      where: s.article_id == ^article_id and s.article_id in subquery(allowed),
      where:
        s.id in subquery(current) or s.id in subquery(published) or
          s.source_working_copy_id in subquery(defaults) or
          s.source_working_copy_id in subquery(edits)
    )
  end
end
