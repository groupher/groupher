defmodule GroupherServer.CMS.DocTree.StalePeerReleaseTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias Test.DocsPublicReadFixture
  alias CMS.DocTree.Commands.{BeginEdit, Enqueue, ReleaseQueue, SaveQueue}
  alias CMS.DocTree.Publish.{Queue, TreeCodec}

  alias CMS.Model.{
    ArticlePublic,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsRelease,
    DocsReleaseArticle,
    DocsReleaseTreeSnapshot,
    DocsTreeNode
  }

  setup do
    {x, doc, _, owner} = mock_article(:doc)
    {:ok, y} = mock_community(owner)
    {:ok, y} = CMS.Docs.Collections.ensure_default(y)
    original = Repo.get!(ArticlePublic, doc.id)
    seed_peer_release(y, doc, owner, original.snapshot_id)

    assert {:ok, opened} =
             BeginEdit.execute(x, doc.id, original.snapshot_id, owner, Ecto.UUID.generate())

    default = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    x_queue = enqueue_and_edit(x, default, owner, "X 的候选标题")
    y_queue = enqueue_and_edit(y, default, owner, "Y 的候选标题")
    assert Repo.get!(ArticlePublic, doc.id).snapshot_id == original.snapshot_id

    %{x: x, y: y, owner: owner, original: original, x_queue: x_queue, y_queue: y_queue}
  end

  test "公开头未变时，Y 可以发布同一篇文章的候选版本", f do
    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(f.y, f.owner)

    assert {:ok, released} =
             ReleaseQueue.execute(
               f.y,
               f.y_queue.queue_revision,
               f.owner,
               Ecto.UUID.generate(),
               token
             )

    public = Repo.get!(ArticlePublic, f.original.article_id)
    assert public.title == "Y 的候选标题"
    refute public.snapshot_id == f.original.snapshot_id
    assert {:ok, queue} = Queue.read(f.y)
    assert queue.public_release_id == released.release_id
    refute Repo.get_by(DocsQueueArticle, queue_id: queue.id, article_id: public.article_id)
  end

  test "X 发布新版本后，Y 的旧候选因公开头冲突被拒绝并保留", f do
    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(f.x, f.owner)

    assert {:ok, _} =
             ReleaseQueue.execute(
               f.x,
               f.x_queue.queue_revision,
               f.owner,
               Ecto.UUID.generate(),
               token
             )

    public = Repo.get!(ArticlePublic, f.original.article_id)
    assert public.title == "X 的候选标题"
    refute public.snapshot_id == f.original.snapshot_id

    member = Repo.get_by!(DocsQueueArticle, queue_id: f.y_queue.id, article_id: public.article_id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
    assert copy.title == "Y 的候选标题"
    assert {:ok, queue} = Queue.read(f.y)
    assert queue.queue_revision == f.y_queue.queue_revision

    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(f.y, f.owner)

    assert {:error, :public_conflict} =
             ReleaseQueue.execute(
               f.y,
               f.y_queue.queue_revision,
               f.owner,
               Ecto.UUID.generate(),
               token
             )

    assert Repo.get!(ArticlePublic, public.article_id).snapshot_id == public.snapshot_id
    assert {:ok, ^queue} = Queue.read(f.y)

    assert Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: public.article_id) ==
             member

    assert Repo.get!(ArticleWorkingCopy, copy.id) == copy
  end

  test "公开头切回原快照仍拒绝之前的队列，重复选择相同快照不推进版本", f do
    id = f.original.article_id
    article = Repo.get!(CMS.Model.Article, id)
    original = Repo.get!(CMS.Model.ArticleSnapshot, f.original.snapshot_id)
    revision = article.doc_publication_revision

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.Public.select_snapshot(article, original, f.owner)
             end)

    assert Repo.get!(CMS.Model.Article, id).doc_publication_revision == revision

    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(f.x, f.owner)

    assert {:ok, _} =
             ReleaseQueue.execute(
               f.x,
               f.x_queue.queue_revision,
               f.owner,
               Ecto.UUID.generate(),
               token
             )

    assert {:ok, _} =
             Repo.transact(fn ->
               CMS.Articles.Public.select_snapshot(article, original, f.owner)
             end)

    assert Repo.get!(ArticlePublic, id).snapshot_id == original.id
    assert Repo.get!(CMS.Model.Article, id).doc_publication_revision == revision + 2

    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(f.y, f.owner)

    assert {:error, :public_conflict} =
             ReleaseQueue.execute(
               f.y,
               f.y_queue.queue_revision,
               f.owner,
               Ecto.UUID.generate(),
               token
             )
  end

  test "发布资源拒绝缺失、未知或来自其他候选的快照", f do
    id = f.original.article_id
    queue = f.y_queue

    assert {:ok, :checked} =
             Repo.transact(fn ->
               alias CMS.DocTree.Publish.ReleaseResources
               alias CMS.DocTree.Publish.Queue.Dequeue
               {:ok, locked} = Dequeue.load_locked(f.y, queue, [id])

               for snapshots <- [
                     %{},
                     %{id => Ecto.UUID.generate()},
                     %{id => f.original.snapshot_id}
                   ] do
                 assert {:error, :doc_public_source_mismatch} =
                          ReleaseResources.lock(locked, snapshots)
               end

               {:ok, :checked}
             end)
  end

  test "错误的队列版本不消费候选或切换公开头", f do
    revision = f.y_queue.queue_revision

    assert {:error, {:queue_version_conflict, :queue_revision, ^revision}} =
             ReleaseQueue.execute(f.y, revision - 1, f.owner, Ecto.UUID.generate())

    assert Repo.get!(ArticlePublic, f.original.article_id) == f.original
    assert {:ok, queue} = Queue.read(f.y)
    assert queue.queue_revision == revision
  end

  defp enqueue_and_edit(community, default, owner, title) do
    assert {:ok, queue} = Queue.read(community)
    entries = [%{article_id: default.article_id, default_revision: default.revision}]

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               entries,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, queued} = Queue.read(community)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queued.id, article_id: default.article_id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, _} =
             SaveQueue.execute(
               community,
               queued.queue_revision,
               default.article_id,
               copy.revision,
               %{title: title},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, edited} = Queue.read(community)
    edited
  end

  # 现有镜像夹具只创建绑定和公开目录。补齐 Y 首次发布的封存记录后再走业务命令。
  defp seed_peer_release(community, doc, owner, snapshot_id) do
    assert {:ok, _} =
             Repo.transact(fn ->
               DocsPublicReadFixture.publish_peer(doc, community)
               {:ok, queue} = Queue.lock_or_create(community)

               nodes =
                 Repo.all_by(DocsTreeNode,
                   community_id: community.id,
                   collection_id: community.docs_collection_id,
                   stage: :public
                 )

               {:ok, tree_json} = TreeCodec.encode(nodes)
               now = DateTime.utc_now(:second)

               tree =
                 %DocsReleaseTreeSnapshot{}
                 |> DocsReleaseTreeSnapshot.changeset(%{
                   community_id: community.id,
                   collection_id: community.docs_collection_id,
                   tree_json: tree_json,
                   created_at: now
                 })
                 |> Repo.insert!()

               release =
                 %DocsRelease{}
                 |> DocsRelease.changeset(%{
                   community_id: community.id,
                   collection_id: community.docs_collection_id,
                   tree_snapshot_id: tree.id,
                   queue_revision: queue.queue_revision,
                   plan_format_version: 1,
                   published_by_id: owner.id,
                   published_at: now
                 })
                 |> Repo.insert!()

               %DocsReleaseArticle{}
               |> DocsReleaseArticle.changeset(%{
                 release_id: release.id,
                 article_id: doc.id,
                 action: :publish,
                 snapshot_id: snapshot_id
               })
               |> Repo.insert!()

               Repo.update!(Ecto.Changeset.change(release, sealed: true))
               Repo.update(Ecto.Changeset.change(queue, public_release_id: release.id))
             end)
  end
end
