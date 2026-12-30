defmodule GroupherServer.CMS.DocTree.MirrorRemovalTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias GroupherServer.FrontDesk
  alias Test.DocsPublicReadFixture
  alias CMS.DocTree.Commands.{BeginEdit, DeleteWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    ArticleBinding,
    ArticlePublic,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsTreeNode
  }

  test "X 发布目录撤下后，匿名访客仍能从 Y 读取同一篇文章的原公开版本" do
    {x, doc, _, owner} = mock_article(:doc)
    {:ok, y} = mock_community(owner)
    {:ok, y} = CMS.Docs.Collections.ensure_default(y)
    x_binding = Repo.get_by!(ArticleBinding, article_id: doc.id, community_id: x.id)

    # 普通镜像命令拒绝 Doc。夹具只准备 Y 的绑定和公开页面，撤下及读取走业务入口。
    y_binding = DocsPublicReadFixture.publish_peer(doc, y)
    x_path = %{community: x.slug, thread: :doc, inner_id: x_binding.inner_id}
    y_path = %{community: y.slug, thread: :doc, inner_id: y_binding.inner_id}

    original = public_version(x_path, doc.id)
    assert public_version(y_path, doc.id) == original

    node =
      Repo.get_by!(DocsTreeNode,
        community_id: x.id,
        collection_id: x.docs_collection_id,
        stage: :draft,
        doc_id: doc.id
      )

    assert {:ok, queue} = Queue.read(x)

    assert {:ok, _} =
             DeleteWorkspaceNode.execute(
               x,
               queue.tree_lock_version,
               queue.queue_revision,
               node.node_id,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = Queue.read(x)
    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(x, owner)

    assert {:ok, _} =
             ReleaseQueue.execute(x, pending.queue_revision, owner, Ecto.UUID.generate(), token)

    assert {:error, %ErrorCat.Error{reason: :article_not_found}} = FrontDesk.article(x_path)
    assert public_version(y_path, doc.id) == original
  end

  test "另一个社区的队列仍依赖默认副本时，发布保留该副本" do
    {x, doc, _, owner} = mock_article(:doc)
    {:ok, y} = mock_community(owner)
    {:ok, y} = CMS.Docs.Collections.ensure_default(y)
    DocsPublicReadFixture.publish_peer(doc, y)
    public = Repo.get!(ArticlePublic, doc.id)

    assert {:ok, opened} =
             BeginEdit.execute(x, doc.id, public.snapshot_id, owner, Ecto.UUID.generate())

    work = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)

    for community <- [x, y] do
      assert {:ok, queue} = Queue.read(community)

      assert {:ok, _} =
               Enqueue.execute(
                 community,
                 queue.queue_revision,
                 [%{article_id: doc.id, default_revision: work.revision}],
                 owner,
                 Ecto.UUID.generate()
               )
    end

    {:ok, before_y} = Queue.read(y)
    member = Repo.get_by!(DocsQueueArticle, queue_id: before_y.id, article_id: doc.id)
    {:ok, pending} = Queue.read(x)
    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(x, owner)

    assert {:ok, _} =
             ReleaseQueue.execute(x, pending.queue_revision, owner, Ecto.UUID.generate(), token)

    assert Repo.get!(ArticleWorkingCopy, work.id).article_id == doc.id
    assert Repo.get_by!(DocsQueueArticle, queue_id: before_y.id, article_id: doc.id) == member
  end

  defp public_version(path, article_id) do
    assert {:ok, %{id: ^article_id} = detail} = FrontDesk.article(path)
    assert {:ok, version} = FrontDesk.project(detail, [:title, :snapshot_id, :plain_text])
    version
  end
end
