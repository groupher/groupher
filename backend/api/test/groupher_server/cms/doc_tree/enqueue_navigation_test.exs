defmodule GroupherServer.CMS.DocTree.EnqueueNavigationTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias CMS.DocTree.Commands.{
    ApproveQueue,
    ConfigureQueue,
    CreateWorkspaceNode,
    Enqueue,
    EnqueueNavigation,
    ReleaseQueue
  }

  alias CMS.DocTree.Publish.Queue
  alias CMS.Docs.Collections
  alias CMS.Model.{Article, ArticlePublic, ArticleWorkingCopy, DocsQueueArticle, DocsTreeNode}

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, site} = Collections.ensure_default(community)
    tab = create(site, owner, %{type: :tab, title: "Docs"})
    group = create(site, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    link =
      create(site, owner, %{
        type: :link,
        title: "Guide link",
        parent_node_id: group.node_id,
        href: "https://example.org/guide"
      })

    page = create(site, owner, %{type: :page, title: "Intro", parent_node_id: group.node_id})

    pin =
      create(site, owner, %{type: :pin, title: "Start", parent_node_id: tab.node_id, href: "/doc"})

    other =
      create(site, owner, %{
        type: :link,
        title: "Other",
        parent_node_id: group.node_id,
        href: "/other"
      })

    %{
      site: site,
      owner: owner,
      tab: tab,
      group: group,
      link: link,
      page: page,
      pin: pin,
      other: other
    }
  end

  test "先入队正文再显式选择 Link，发布后只补发 Pin，其他草稿及正文版本不变", f do
    enqueue_page(f)
    before = queue!(f.site)
    command = Ecto.UUID.generate()
    assert {:ok, result} = stage(f, before, [f.link.node_id], command)
    assert result.queue_revision == before.queue_revision + 1
    assert {:ok, ^result} = stage(f, before, [f.link.node_id], command)
    assert queue!(f.site).tree_lock_version == before.tree_lock_version
    release(f)

    assert nodes(f.site, :public) ==
             MapSet.new([f.tab.node_id, f.group.node_id, f.page.node_id, f.link.node_id])

    assert lane(f.site, f.group.node_id) == [f.link.node_id, f.page.node_id]
    assert {:ok, workspace} = CMS.DocTree.WorkspaceRead.read(f.site, f.owner)
    flags = Map.new(workspace.nodes, &{&1.node_id, &1.published})
    assert flags[f.link.node_id]
    refute flags[f.pin.node_id]
    refute flags[f.other.node_id]
    public = Repo.get!(ArticlePublic, f.page.article_id)
    queue = queue!(f.site)
    assert {:ok, _} = stage(f, queue, [f.pin.node_id])
    refute Repo.exists?(from(m in DocsQueueArticle, where: m.queue_id == ^queue.id))
    release(f)

    assert nodes(f.site, :public) ==
             MapSet.new([
               f.tab.node_id,
               f.group.node_id,
               f.page.node_id,
               f.link.node_id,
               f.pin.node_id
             ])

    assert MapSet.member?(nodes(f.site, :draft), f.other.node_id)
    assert Repo.get!(ArticlePublic, f.page.article_id) == public
  end

  test "拒绝缺失父链、混入正式页、重复选择、跨集合、旧版本和无权调用", f do
    assert {:error, _} = stage(f, queue!(f.site), [f.pin.node_id])
    enqueue_page(f)
    {:ok, peer} = Collections.create(f.site, %{slug: "peer", title: "Peer"})
    other = create(peer, f.owner, %{type: :tab, title: "Other collection"})
    queue = queue!(f.site)

    for ids <- [
          [],
          [f.pin.node_id, f.page.node_id],
          [f.pin.node_id, f.pin.node_id],
          [f.pin.node_id, other.node_id]
        ] do
      assert {:error, _} = stage(f, queue, ids)
      assert queue!(f.site) == queue
    end

    {:ok, outsider} = db_insert(:user)
    assert {:error, _} = stage(%{f | owner: outsider}, queue, [f.pin.node_id])

    assert {:error, _} =
             stage(f, %{queue | tree_lock_version: queue.tree_lock_version - 1}, [f.pin.node_id])

    assert {:ok, _} = stage(f, queue, [f.pin.node_id])
    assert {:error, _} = stage(f, queue, [f.link.node_id])
    assert {:error, _} = stage(f, queue!(f.site), [f.pin.node_id])
  end

  test "站内链接只引用候选树中的正式页面，不自动补入其他草稿", f do
    collection = Repo.get!(CMS.Model.DocsCollection, f.site.docs_collection_id)
    base = "/#{f.site.slug}/doc?collection=#{collection.slug}&node="

    valid =
      create(f.site, f.owner, %{
        type: :link,
        title: "Intro reference",
        parent_node_id: f.group.node_id,
        href: base <> f.page.node_id
      })

    missing =
      create(f.site, f.owner, %{
        type: :pin,
        title: "Missing",
        parent_node_id: f.tab.node_id,
        href: base <> Ecto.UUID.generate()
      })

    enqueue_page(f)
    queue = queue!(f.site)

    assert {:error, :docs_navigation_target_missing} =
             stage(f, queue, [valid.node_id, missing.node_id])

    assert queue!(f.site) == queue
    assert {:ok, _} = stage(f, queue, [valid.node_id])
    release(f)
    assert MapSet.member?(nodes(f.site, :public), valid.node_id)
    refute MapSet.member?(nodes(f.site, :public), missing.node_id)
  end

  test "一次选择多个导航节点只推进一次队列版本，已批准计划须重新审批", f do
    enqueue_page(f)
    queue = queue!(f.site)

    assert {:ok, _} =
             ConfigureQueue.execute(
               f.site,
               queue.approval_policy_revision,
               true,
               true,
               f.owner,
               Ecto.UUID.generate()
             )

    before = queue!(f.site)

    assert {:ok, _} =
             ApproveQueue.execute(f.site, before.queue_revision, f.owner, Ecto.UUID.generate())

    assert {:ok, result} = stage(f, before, [f.pin.node_id, f.link.node_id])
    assert result.queue_revision == before.queue_revision + 1

    assert {:error, :docs_approval_required} =
             ReleaseQueue.execute(f.site, result.queue_revision, f.owner, Ecto.UUID.generate())

    assert {:ok, _} =
             ApproveQueue.execute(f.site, result.queue_revision, f.owner, Ecto.UUID.generate())

    release(f)
    assert lane(f.site, f.group.node_id) == [f.link.node_id, f.page.node_id]
    refute MapSet.member?(nodes(f.site, :public), f.other.node_id)
  end

  defp stage(f, queue, ids, command_id \\ Ecto.UUID.generate()) do
    EnqueueNavigation.execute(
      f.site,
      queue.tree_lock_version,
      queue.queue_revision,
      ids,
      f.owner,
      command_id
    )
  end

  defp enqueue_page(f) do
    article = Repo.get!(Article, f.page.article_id)
    work = Repo.get!(ArticleWorkingCopy, f.page.working_copy_id)
    attrs = %{title: "Intro", body_bag: mock_body_bag(mock_rich_text("Intro"))}

    assert {:ok, saved} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               article,
               f.site,
               work.id,
               attrs,
               work.revision,
               f.owner,
               Ecto.UUID.generate()
             )

    entries = [%{article_id: article.id, default_revision: saved.revision}]

    assert {:ok, _} =
             Enqueue.execute(
               f.site,
               queue!(f.site).queue_revision,
               entries,
               f.owner,
               Ecto.UUID.generate()
             )
  end

  defp release(f) do
    assert {:ok, _} =
             ReleaseQueue.execute(
               f.site,
               queue!(f.site).queue_revision,
               f.owner,
               Ecto.UUID.generate()
             )
  end

  defp create(site, owner, attrs) do
    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               site,
               queue!(site).tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )

    node
  end

  defp queue!(site) do
    assert {:ok, queue} = Queue.read(site)
    queue
  end

  defp nodes(site, stage) do
    Repo.all(
      from(n in DocsTreeNode,
        where: n.collection_id == ^site.docs_collection_id and n.stage == ^stage,
        select: n.node_id
      )
    )
    |> MapSet.new()
  end

  defp lane(site, parent) do
    Repo.all(
      from(n in DocsTreeNode,
        where:
          n.collection_id == ^site.docs_collection_id and n.stage == :public and
            n.parent_node_id == ^parent,
        order_by: n.index,
        select: n.node_id
      )
    )
  end
end
