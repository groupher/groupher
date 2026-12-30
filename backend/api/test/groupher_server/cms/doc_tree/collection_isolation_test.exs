defmodule GroupherServer.CMS.DocTree.CollectionIsolationTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias CMS.Docs.Collections
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, DeleteWorkspaceNode, Enqueue, ReleaseQueue}
  alias CMS.DocTree.Publication.Query
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsRelease,
    DocsTreeNode
  }

  test "同社区两个集合独立建树、入队和发布，相同命令不能跨集合重放" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    assert {:ok, primary} = Collections.ensure_default(community)
    assert {:ok, cloud} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    assert primary.id == cloud.id
    refute primary.docs_collection_id == cloud.docs_collection_id

    first = enqueue_page(primary, owner, "Getting started")
    second = enqueue_page(cloud, owner, "Cloud setup")
    refute first.queue.id == second.queue.id
    assert first.queue.queue_revision == second.queue.queue_revision

    assert_pages(primary, :draft, [first.article_id])
    assert_pages(cloud, :draft, [second.article_id])
    assert_members(first.queue, [first.article_id])
    assert_members(second.queue, [second.article_id])

    command_id = Ecto.UUID.generate()
    revision = first.queue.queue_revision
    assert {:ok, published} = ReleaseQueue.execute(primary, revision, owner, command_id)
    assert {:ok, ^published} = ReleaseQueue.execute(primary, revision, owner, command_id)

    assert {:error, %ErrorCat.Error{reason: :command_id_conflict}} =
             ReleaseQueue.execute(cloud, revision, owner, command_id)

    assert_pages(primary, :public, [first.article_id])
    assert_pages(cloud, :public, [])
    assert_members(first.queue, [])
    assert_members(second.queue, [second.article_id])
    assert {:ok, pending} = Queue.read(cloud)
    assert pending.id == second.queue.id
    assert pending.queue_revision == revision

    assert {:ok, released} =
             ReleaseQueue.execute(cloud, pending.queue_revision, owner, Ecto.UUID.generate())

    refute published.release_id == released.release_id

    assert Repo.get!(DocsRelease, published.release_id).collection_id ==
             primary.docs_collection_id

    assert Repo.get!(DocsRelease, released.release_id).collection_id == cloud.docs_collection_id
    assert_pages(primary, :public, [first.article_id])
    assert_pages(cloud, :public, [second.article_id])
    assert_members(second.queue, [])
  end

  test "预览后新增公开位置使确认失效，保留队列和候选副本" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, primary} = Collections.ensure_default(community)
    {:ok, cloud} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    %{article_id: id, queue: queue} = enqueue_page(primary, owner, "Shared guide")
    {:ok, _} = ReleaseQueue.execute(primary, queue.queue_revision, owner, Ecto.UUID.generate())
    public = Repo.get!(ArticlePublic, id)

    assert {:ok, opened} =
             CMS.DocTree.Commands.BeginEdit.execute(
               primary,
               id,
               public.snapshot_id,
               owner,
               Ecto.UUID.generate()
             )

    work = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    {:ok, current} = Queue.read(primary)

    assert {:ok, _} =
             Enqueue.execute(
               primary,
               current.queue_revision,
               [%{article_id: id, default_revision: work.revision}],
               owner,
               Ecto.UUID.generate()
             )

    {:ok, pending} = Queue.read(primary)
    member = Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
    assert {:ok, %{token: stale}} = CMS.Docs.Impact.preview(primary, owner)
    add_public_mirror(cloud, id)

    assert {:error, :docs_impact_confirmation_required} =
             ReleaseQueue.execute(
               primary,
               pending.queue_revision,
               owner,
               Ecto.UUID.generate(),
               stale
             )

    assert {:ok, ^pending} = Queue.read(primary)
    assert Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: id) == member
    assert Repo.get!(ArticleWorkingCopy, copy.id) == copy
    assert Repo.get!(ArticlePublic, id) == public

    assert {:ok, %{token: fresh}} = CMS.Docs.Impact.preview(primary, owner)

    assert {:ok, _} =
             ReleaseQueue.execute(
               primary,
               pending.queue_revision,
               owner,
               Ecto.UUID.generate(),
               fresh
             )
  end

  test "撤下一个集合的共享页面后，另一集合保留公开版本，原集合仍可读取历史" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    assert {:ok, primary} = Collections.ensure_default(community)
    assert {:ok, cloud} = Collections.create(community, %{slug: "cloud", title: "Cloud"})

    %{article_id: article_id, queue: queue} = enqueue_page(primary, owner, "Shared guide")

    assert {:ok, published} =
             ReleaseQueue.execute(primary, queue.queue_revision, owner, Ecto.UUID.generate())

    binding = Repo.get_by!(ArticleBinding, community_id: community.id, article_id: article_id)
    public = Repo.get!(ArticlePublic, article_id)
    add_public_mirror(cloud, article_id)

    assert_pages(primary, :public, [article_id])
    assert_pages(cloud, :public, [article_id])

    assert {:ok, %{page: page} = history} =
             Query.release(primary, owner, published.release_id, article_id)

    assert page.title == "Shared guide"

    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: primary.docs_collection_id,
        stage: :draft,
        doc_id: article_id
      )

    assert {:ok, current} = Queue.read(primary)

    assert {:ok, removed} =
             DeleteWorkspaceNode.execute(
               primary,
               current.tree_lock_version,
               current.queue_revision,
               node.node_id,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(primary, owner)

    assert {:ok, withdrawn} =
             ReleaseQueue.execute(
               primary,
               removed.queue_revision,
               owner,
               Ecto.UUID.generate(),
               token
             )

    assert_pages(primary, :public, [])
    assert_pages(cloud, :public, [article_id])
    assert Repo.get!(ArticlePublic, article_id).snapshot_id == public.snapshot_id

    assert Repo.get_by!(ArticleBinding, community_id: community.id, article_id: article_id) ==
             binding

    assert {:ok, ^history} = Query.release(primary, owner, published.release_id, article_id)

    assert {:error, :docs_publication_unavailable} =
             Query.release(primary, owner, withdrawn.release_id, article_id)

    assert {:error, :docs_publication_unavailable} =
             Query.release(cloud, owner, published.release_id, article_id)
  end

  test "只发布共享页面时封存当时的正文版本，不增加发布成员" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, primary} = Collections.ensure_default(community)
    {:ok, cloud} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    %{article_id: id, queue: queue} = enqueue_page(primary, owner, "Shared guide")
    {:ok, _} = ReleaseQueue.execute(primary, queue.queue_revision, owner, Ecto.UUID.generate())
    snapshot_id = Repo.get!(ArticlePublic, id).snapshot_id

    target =
      Repo.all(
        from(n in DocsTreeNode,
          where: n.collection_id == ^primary.docs_collection_id and n.stage == :public,
          select:
            map(n, [
              :node_id,
              :type,
              :parent_node_id,
              :index,
              :title,
              :href,
              :doc_id,
              :marker,
              :badge,
              :hidden
            ])
        )
      )

    assert {:ok, %{queue: pending}} =
             Repo.transact(fn ->
               {:ok, queue} = Queue.lock_or_create(cloud)

               Queue.reconcile_tree(
                 cloud,
                 queue,
                 queue.queue_revision,
                 [],
                 target,
                 owner,
                 Ecto.UUID.generate()
               )
             end)

    assert_members(pending, [])
    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(cloud, owner)

    assert {:ok, released} =
             ReleaseQueue.execute(
               cloud,
               pending.queue_revision,
               owner,
               Ecto.UUID.generate(),
               token
             )

    assert_pages(cloud, :public, [id])

    refute Repo.exists?(
             from(m in CMS.Model.DocsReleaseArticle, where: m.release_id == ^released.release_id)
           )

    assert {:ok, %{page: %{id: ^snapshot_id, title: "Shared guide"}}} =
             Query.release(cloud, owner, released.release_id, id)

    release = Repo.get!(DocsRelease, released.release_id)
    tree = Repo.get!(CMS.Model.DocsReleaseTreeSnapshot, release.tree_snapshot_id)
    assert tree.tree_json["page_snapshots"] == %{id => snapshot_id}
  end

  # 建页命令创建新文章。夹具仅补齐同一社区绑定下的第二个公开位置。
  defp add_public_mirror(community, article_id) do
    Enum.reduce([:tab, :group, :page], nil, fn type, parent ->
      attrs = %{
        community_id: community.id,
        collection_id: community.docs_collection_id,
        stage: :public,
        node_id: Ecto.UUID.generate(),
        parent_node_id: parent,
        type: type,
        title: "Cloud",
        index: 0,
        doc_id: if(type == :page, do: article_id)
      }

      node = Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, attrs))
      node.node_id
    end)
  end

  defp enqueue_page(community, owner, title) do
    tab = create_node(community, owner, %{type: :tab, title: "Docs"})

    group =
      create_node(community, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    page =
      create_node(community, owner, %{type: :page, title: title, parent_node_id: group.node_id})

    article = Repo.get!(Article, page.article_id)
    work = Repo.get!(ArticleWorkingCopy, page.working_copy_id)
    attrs = %{title: title, body_bag: mock_body_bag(mock_rich_text(title))}

    assert {:ok, saved} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               article,
               community,
               work.id,
               attrs,
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               [%{article_id: article.id, default_revision: saved.revision}],
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = Queue.read(community)
    %{article_id: article.id, queue: pending}
  end

  defp create_node(community, owner, attrs) do
    assert {:ok, queue} = Queue.read(community)

    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               community,
               queue.tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )

    node
  end

  defp assert_pages(community, stage, expected) do
    pages =
      Repo.all(
        from(node in DocsTreeNode,
          where:
            node.community_id == ^community.id and
              node.collection_id == ^community.docs_collection_id and
              node.stage == ^stage and node.type == :page,
          select: node.doc_id
        )
      )

    assert pages == expected
  end

  defp assert_members(queue, expected) do
    members =
      Repo.all(
        from(member in DocsQueueArticle,
          where: member.queue_id == ^queue.id,
          select: member.article_id
        )
      )

    assert members == expected
  end
end
