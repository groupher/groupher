defmodule GroupherServer.CMS.DocTree.MirrorHistoryDocsReleaseMatrixTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias GroupherServer.FrontDesk
  alias Test.DocsPublicReadFixture
  alias CMS.DocTree.Commands.{DeleteWorkspaceNode, ReleaseQueue}
  alias CMS.DocTree.Publication.Query
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{ArticleBinding, DocsRelease, DocsTreeNode}

  test "跨社区撤下保留来源封存和共享评论，另一社区仍公开原正文" do
    {source, doc, _, owner} = mock_article(:doc)
    {:ok, peer} = mock_community(owner)
    {:ok, peer} = CMS.Docs.Collections.ensure_default(peer)
    peer_binding = DocsPublicReadFixture.publish_peer(doc, peer)
    binding = Repo.get_by!(ArticleBinding, article_id: doc.id, community_id: source.id)
    release = Repo.get_by!(DocsRelease, collection_id: source.docs_collection_id, sealed: true)
    assert {:ok, history} = Query.release(source, owner, release.id, doc.id)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               source,
               :doc,
               binding.inner_id,
               mock_comment(),
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, original} = CMS.Comments.fetch_comment(comment.id)
    path = %{community: peer.slug, thread: :doc, inner_id: peer_binding.inner_id}
    assert {:ok, detail} = FrontDesk.article(path)
    assert {:ok, version} = FrontDesk.project(detail, [:title, :snapshot_id, :plain_text])

    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: source.docs_collection_id,
        stage: :draft,
        doc_id: doc.id
      )

    assert {:ok, queue} = Queue.read(source)

    assert {:ok, removed} =
             DeleteWorkspaceNode.execute(
               source,
               queue.tree_lock_version,
               queue.queue_revision,
               node.node_id,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(source, owner)

    assert {:ok, _} =
             ReleaseQueue.execute(
               source,
               removed.queue_revision,
               owner,
               Ecto.UUID.generate(),
               token
             )

    assert {:ok, ^history} = Query.release(source, owner, release.id, doc.id)
    assert {:ok, ^original} = CMS.Comments.fetch_comment(comment.id)
    assert {:ok, detail} = FrontDesk.article(path)
    assert detail.id == doc.id
    assert {:ok, ^version} = FrontDesk.project(detail, [:title, :snapshot_id, :plain_text])
  end
end
