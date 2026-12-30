defmodule GroupherServer.CMS.DocTree.UnlistedPageTest do
  use GroupherServer.TestMate, async: false

  alias CMS.DocTree.Commands.{ReleaseQueue, UpdateWorkspaceNode}
  alias CMS.DocTree.Publish.{Queue, TreeCodec}
  alias CMS.Model.{ArticleBinding, DocsQueueTreeChange, DocsQueueTreeContributor, DocsTreeNode}

  test "未列出页保留直达权限，队列、发布及移回导航均保留独立标记" do
    {community, article, _, owner} = mock_article(:doc)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :draft)
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: site.id)
    path = %{community: site.slug, thread: :doc, inner_id: binding.inner_id}
    assert {:ok, %{tabs: tabs}} = CMS.DocTree.read_public(site)
    assert Jason.encode!(tabs) =~ article.id

    for unlisted <- [true, false] do
      assert {:ok, queue} = Queue.read(site)

      assert {:ok, _} =
               UpdateWorkspaceNode.execute(
                 site,
                 queue.tree_lock_version,
                 page.node_id,
                 %{unlisted: unlisted},
                 owner,
                 Ecto.UUID.generate()
               )

      assert {:ok, pending} = Queue.read(site)

      assert [%{target: target} = change] =
               Repo.all_by(DocsQueueTreeChange, queue_id: pending.id, node_id: page.node_id)

      assert target["unlisted"] == unlisted
      assert target["hidden"] == false
      assert {:ok, [%{target: %{unlisted: ^unlisted}}]} = TreeCodec.decode_changes([change])

      assert %{user_id: author_id} =
               Repo.get_by!(DocsQueueTreeContributor,
                 queue_id: pending.id,
                 node_id: page.node_id,
                 field_name: "unlisted"
               )

      assert author_id == owner.id

      assert {:ok, _} =
               ReleaseQueue.execute(site, pending.queue_revision, owner, Ecto.UUID.generate())

      for stage <- [:draft, :public] do
        assert %DocsTreeNode{hidden: false, unlisted: ^unlisted} =
                 Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: stage)
      end

      assert {:ok, %{tabs: tabs}} = CMS.DocTree.read_public(site)
      assert String.contains?(Jason.encode!(tabs), article.id) == not unlisted
      assert {:ok, %{id: id}} = CMS.FrontDesk.article(path)
      assert id == article.id
    end
  end

  test "仅 Page 可设为未列出，显式 Link 和 Pin 保留导航入口" do
    {community, article, _, _} = mock_article(:doc)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :public)

    group =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        node_id: page.parent_node_id,
        stage: :public
      )

    href = "/#{site.slug}/doc?collection=default&node=#{page.node_id}"

    for {type, parent, title} <- [
          {:link, group.node_id, "Explicit Link"},
          {:pin, group.parent_node_id, "Explicit Pin"}
        ] do
      attrs = %{
        community_id: site.id,
        collection_id: site.docs_collection_id,
        stage: :public,
        type: type,
        node_id: Ecto.UUID.generate(),
        parent_node_id: parent,
        title: title,
        index: 1,
        href: href
      }

      node = Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, attrs))

      assert {:error, :invalid_public_node} =
               CMS.DocTree.Publish.TargetTree.build([%{node | unlisted: true}], [])
    end

    Repo.update!(DocsTreeNode.changeset(page, %{unlisted: true}))
    assert {:ok, %{tabs: tabs}} = CMS.DocTree.read_public(site)
    navigation = Jason.encode!(tabs)
    assert navigation =~ "Explicit Link"
    assert navigation =~ "Explicit Pin"
    refute navigation =~ article.id
  end
end
