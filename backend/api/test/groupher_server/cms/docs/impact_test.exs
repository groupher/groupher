defmodule GroupherServer.CMS.Docs.ImpactTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias Test.DocsPublicReadFixture
  alias CMS.Docs.{Collections, Impact}
  alias CMS.Docs.Commands.MirrorPage

  alias CMS.DocTree.Commands.{
    BeginEdit,
    CreateWorkspaceNode,
    Enqueue,
    ReleaseQueue,
    UpdateWorkspaceNode
  }

  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    ArticleBinding,
    ArticlePublic,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsTreeNode
  }

  test "普通候选无需确认，新增镜像后必须使用当前操作者的摘要" do
    {site, doc, _, owner} = mock_article(:doc)
    queue = enqueue(site, doc, owner)

    assert {:ok, %{token: nil, article_ids: [], public_article_ids: []}} =
             Impact.preview(site, owner)

    peer = peer_site(owner)
    DocsPublicReadFixture.publish_peer(doc, peer)

    assert {:ok, %{token: token, article_ids: [id], public: true, locations: locations}} =
             Impact.preview(site, owner)

    assert id == doc.id
    assert is_binary(token)
    assert Enum.any?(locations, &String.contains?(&1, peer.title))
    assert {:ok, %{token: ^token}} = Impact.preview(site, owner)

    assert {:error, :docs_impact_confirmation_required} =
             ReleaseQueue.execute(site, queue.queue_revision, owner, Ecto.UUID.generate())

    assert {:ok, ^queue} = Queue.read(site)
    {:ok, other} = db_insert(:user)

    assert {:error, :docs_impact_confirmation_required} =
             Impact.verify(site, queue, other, token)

    assert {:ok, :pass} = Impact.verify(site, queue, owner, token)
  end

  test "新位置和候选副本修订都会使旧确认失效" do
    {site, doc, _, owner} = mock_article(:doc)
    queue = enqueue(site, doc, owner)
    DocsPublicReadFixture.publish_peer(doc, peer_site(owner))
    assert {:ok, %{token: first}} = Impact.preview(site, owner)

    DocsPublicReadFixture.publish_peer(doc, peer_site(owner))
    assert {:error, :docs_impact_confirmation_required} = Impact.verify(site, queue, owner, first)
    assert {:ok, %{token: second}} = Impact.preview(site, owner)
    refute first == second

    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: doc.id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
    Repo.update!(Ecto.Changeset.change(copy, revision: copy.revision + 1))

    assert {:error, :docs_impact_confirmation_required} =
             Impact.verify(site, queue, owner, second)

    assert {:ok, %{token: third}} = Impact.preview(site, owner)
    refute second == third
  end

  test "隐藏的社区名称不出现在提示中，受众变化仍使确认失效" do
    {site, doc, _, owner} = mock_article(:doc)
    queue = enqueue(site, doc, owner)
    peer = private_peer()
    DocsPublicReadFixture.publish_peer(doc, peer)

    assert {:ok, %{token: token, locations: locations}} = Impact.preview(site, owner)
    assert is_binary(token)
    refute Enum.any?(locations, &String.contains?(&1, peer.title))

    assert {:ok, %{token: nil, article_ids: [id], public_article_ids: [], locations: ^locations}} =
             Impact.for_articles(site, [doc.id], owner)

    assert id == doc.id

    assert {1, _} =
             Repo.delete_all(
               from(p in "private_communities", prefix: "cms", where: p.community_id == ^peer.id)
             )

    assert {:error, :docs_impact_confirmation_required} = Impact.verify(site, queue, owner, token)
  end

  test "只新增目录位置时，预览区分已有公开页和待公开位置" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, target} = Collections.create(site, %{slug: "mirror", title: "Mirror"})

    nodes =
      Repo.all(
        from(n in DocsTreeNode,
          where: n.collection_id == ^site.docs_collection_id and n.stage == :public,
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

    assert {:ok, _} =
             Repo.transact(fn ->
               {:ok, queue} = Queue.lock_or_create(target)

               Queue.reconcile_tree(
                 target,
                 queue,
                 queue.queue_revision,
                 [],
                 nodes,
                 owner,
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, %{token: token, public: true, will_be_public: true, article_ids: [id]}} =
             Impact.preview(target, owner)

    assert is_binary(token)
    assert id == doc.id
  end

  test "展示批读逐篇过滤无权或不属于集合的文章" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, other} = db_insert(:user)
    {:ok, sibling} = Collections.create(site, %{slug: "other", title: "Other"})
    DocsPublicReadFixture.publish_peer(doc, peer_site(owner))

    assert {:ok, %{article_ids: [id], public: true}} = Impact.for_articles(site, [doc.id], owner)
    assert id == doc.id

    assert {:ok, %{article_ids: [], public_article_ids: [], locations: []}} =
             Impact.for_articles(site, [doc.id], other)

    assert {:error, _} = Impact.preview(site, other)

    assert {:ok, %{article_ids: [], public_article_ids: [], locations: []}} =
             Impact.for_articles(sibling, [doc.id], owner)

    {unrelated_site, unrelated, _, _} = mock_article(:doc)
    {_, local, _, _} = mock_article(:doc, site, owner)
    {_, private, _, _} = mock_article(:doc, site, owner)
    hidden = private_peer()
    DocsPublicReadFixture.publish_peer(private, hidden)
    ids = [doc.id, unrelated.id, local.id, private.id, Ecto.UUID.generate(), doc.id]
    shared = Enum.sort([doc.id, private.id])

    assert {:ok, %{article_ids: ^shared, public_article_ids: [^id], locations: locations}} =
             Impact.for_articles(site, ids, owner)

    refute Enum.any?(locations, &String.contains?(&1, unrelated_site.title))
    refute Enum.any?(locations, &String.contains?(&1, hidden.title))

    assert {:error, _} = Impact.for_articles(site, [doc.id, "invalid"], owner)
    assert {:error, _} = Impact.preview(%{site | docs_collection_id: nil}, owner)
  end

  test "同社区隐藏和未列出镜像均可按编号读取，导航与节点直达仍按各自规则过滤" do
    {site, hidden, _, owner} = mock_article(:doc)
    {_, direct, _, _} = mock_article(:doc, site, owner)
    {:ok, target} = Collections.create(site, %{slug: "mirror", title: "Mirror"})
    {:ok, queue} = Queue.read(target)

    assert {:ok, tab} =
             CreateWorkspaceNode.execute(
               target,
               queue.tree_lock_version,
               %{type: :tab, title: "Docs"},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, group} =
             CreateWorkspaceNode.execute(
               target,
               tab.tree_revision,
               %{type: :group, title: "Guide", parent_node_id: tab.node_id},
               owner,
               Ecto.UUID.generate()
             )

    nodes =
      for {doc, patch} <- [{hidden, %{hidden: true}}, {direct, %{unlisted: true}}] do
        assert {:ok, current} = Queue.read(target)

        attrs = %{
          article_id: doc.id,
          source_community: site.slug,
          source_collection_id: site.docs_collection_id,
          parent_node_id: group.node_id
        }

        assert {:ok, mirrored} =
                 MirrorPage.execute(
                   target,
                   current.tree_lock_version,
                   attrs,
                   owner,
                   Ecto.UUID.generate()
                 )

        assert {:ok, _} =
                 UpdateWorkspaceNode.execute(
                   target,
                   mirrored.tree_revision,
                   mirrored.node_id,
                   patch,
                   owner,
                   Ecto.UUID.generate()
                 )

        assert {:ok, preview} = Impact.preview(target, owner)
        assert preview.will_be_public
        assert doc.id in preview.article_ids
        mirrored.node_id
      end

    [hidden_node, direct_node] = nodes
    assert {:ok, pending} = Queue.read(target)
    assert {:ok, %{token: token}} = Impact.preview(target, owner)

    assert {:ok, _} =
             ReleaseQueue.execute(
               target,
               pending.queue_revision,
               owner,
               Ecto.UUID.generate(),
               token
             )

    assert {:ok, nil} = CMS.DocTree.read_public_node(target, hidden_node)
    assert {:ok, %{unlisted: true}} = CMS.DocTree.read_public_node(target, direct_node)
    assert {:ok, %{tabs: []}} = CMS.DocTree.read_public(target)

    assert {:ok, summary} = Impact.for_articles(site, [hidden.id, direct.id], owner)
    assert summary.article_ids == Enum.sort([hidden.id, direct.id])
    assert summary.public_article_ids == Enum.sort([hidden.id, direct.id])
    assert summary.public
    assert {:ok, only_hidden} = Impact.for_articles(site, [hidden.id], owner)
    assert only_hidden.article_ids == [hidden.id]
    assert only_hidden.public_article_ids == [hidden.id]
    assert only_hidden.public

    original =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        doc_id: hidden.id,
        stage: :public
      )

    assert {:ok, %{unlisted: false}} = CMS.DocTree.read_public_node(site, original.node_id)
  end

  test "私有来源的隐藏镜像发布后可匿名按编号读取，发布前后均提示公开风险" do
    {source, doc, _, owner} = mock_article(:doc)
    make_private(source)
    target = peer_site(owner)
    {:ok, queue} = Queue.read(target)

    {:ok, tab} =
      CreateWorkspaceNode.execute(
        target,
        queue.tree_lock_version,
        %{type: :tab, title: "Docs"},
        owner,
        Ecto.UUID.generate()
      )

    {:ok, group} =
      CreateWorkspaceNode.execute(
        target,
        tab.tree_revision,
        %{type: :group, title: "Guide", parent_node_id: tab.node_id},
        owner,
        Ecto.UUID.generate()
      )

    attrs = %{
      article_id: doc.id,
      source_community: source.slug,
      source_collection_id: source.docs_collection_id,
      parent_node_id: group.node_id
    }

    assert {:ok, mirror} =
             MirrorPage.execute(target, group.tree_revision, attrs, owner, Ecto.UUID.generate())

    assert {:ok, _} =
             UpdateWorkspaceNode.execute(
               target,
               mirror.tree_revision,
               mirror.node_id,
               %{hidden: true},
               owner,
               Ecto.UUID.generate()
             )

    binding = Repo.get_by!(ArticleBinding, community_id: target.id, article_id: doc.id)
    path = %{community: target.slug, thread: :doc, inner_id: binding.inner_id}
    assert {:error, %{reason: :article_not_found}} = CMS.FrontDesk.article(path)

    assert {:ok, %{token: token, public: false, will_be_public: true}} =
             Impact.preview(target, owner)

    assert is_binary(token)
    {:ok, queue} = Queue.read(target)

    assert {:ok, _} =
             ReleaseQueue.execute(
               target,
               queue.queue_revision,
               owner,
               Ecto.UUID.generate(),
               token
             )

    assert {:ok, %{id: id}} = CMS.FrontDesk.article(path)
    assert id == doc.id
    assert {:ok, nil} = CMS.DocTree.read_public_node(target, mirror.node_id)
    assert {:ok, tree} = CMS.DocTree.read_public(target)
    refute Jason.encode!(tree) =~ doc.id

    assert {:ok, %{public: true, public_article_ids: [^id]}} =
             Impact.for_articles(source, [doc.id], owner)
  end

  defp private_peer do
    {:ok, other} = db_insert(:user)
    make_private(peer_site(other))
  end

  defp make_private(peer) do
    # 夹具只设置私有社区事实，真实镜像和发布预览均走原有入口。
    assert {1, _} =
             Repo.insert_all(
               "private_communities",
               [%{community_id: peer.id, boundary: 1, operation_ref: Ecto.UUID.bingenerate()}],
               prefix: "cms"
             )

    peer
  end

  defp peer_site(owner) do
    {:ok, site} = mock_community(owner)
    {:ok, site} = Collections.ensure_default(site)
    site
  end

  defp enqueue(site, doc, owner) do
    public = Repo.get!(ArticlePublic, doc.id)

    assert {:ok, opened} =
             BeginEdit.execute(site, doc.id, public.snapshot_id, owner, Ecto.UUID.generate())

    work = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    {:ok, queue} = Queue.read(site)

    assert {:ok, _} =
             Enqueue.execute(
               site,
               queue.queue_revision,
               [%{article_id: doc.id, default_revision: work.revision}],
               owner,
               Ecto.UUID.generate()
             )

    {:ok, queue} = Queue.read(site)
    queue
  end
end
