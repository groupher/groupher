defmodule GroupherServer.Test.CMS.DocCoverTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.DocCover
  alias CMS.Docs.Collections
  alias CMS.Docs.Commands.MirrorPage
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, ReleaseQueue, UpdateWorkspaceNode}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{ArticleBinding, ArticlePublic, CommunityAdmin, DocsTreeNode}

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, first} = Collections.ensure_default(community)
    {:ok, second} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    %{owner: owner, first: first, second: second}
  end

  test "a default collection does not authorize an unselected cover", %{
    owner: owner,
    first: first
  } do
    community = %{first | docs_collection_id: nil}
    assert {:error, :invalid_docs_collection} = DocCover.read(community)

    assert {:error, :invalid_docs_collection} =
             DocCover.add_card(community, Ecto.UUID.generate(), owner, Ecto.UUID.generate())
  end

  test "cards, order and receipts stay local even with identical logical node IDs", context do
    %{owner: owner, first: first, second: second} = context
    group = Ecto.UUID.generate()
    publish_group(first, group, "Desktop")
    publish_group(second, group, "Cloud")
    command = Ecto.UUID.generate()

    assert {:ok, desktop} = DocCover.add_card(first, group, owner, command)
    assert {:ok, ^desktop} = DocCover.add_card(first, group, owner, command)
    assert {:error, _} = DocCover.add_card(second, group, owner, command)
    assert {:ok, %{cards: []}} = DocCover.read(second)

    assert {:ok, cloud} = DocCover.add_card(second, group, owner, Ecto.UUID.generate())
    assert cloud.id != desktop.id
    assert cloud.index == 0

    assert {:error, _} =
             DocCover.reorder_cards(second, [desktop.id], owner, Ecto.UUID.generate())

    assert {:error, _} =
             DocCover.update_card_appearance(
               second,
               desktop.id,
               %{light: %{}, dark: %{}},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{cards: [%{title: "Desktop", items: [%{title: "Desktop link"}]}]}} =
             DocCover.read(first)

    assert {:ok, %{cards: [%{title: "Cloud", items: [%{title: "Cloud link"}]}]}} =
             DocCover.read(second)

    assert {:ok, _} = DocCover.remove_card(second, group, owner, Ecto.UUID.generate())
    assert {:ok, %{cards: []}} = DocCover.read(second)
    assert {:ok, %{cards: [%{title: "Desktop"}]}} = DocCover.read(first)
  end

  for {slug, suffix} <- [{nil, "doc"}, {"install-guide", "install-guide"}] do
    test "跨社区镜像卡片和置顶页使用公开树的完整地址，工作台仍指向编辑器（#{suffix}）", %{
      owner: owner,
      first: target
    } do
      {:ok, community} = mock_community(owner)
      {:ok, source} = Collections.ensure_default(community)
      mock_article(:doc, target, owner)

      attrs = %{
        title: "桌面安装",
        slug: unquote(slug),
        body_bag: mock_body_bag(mock_rich_text("安装步骤"))
      }

      assert {:ok, page} = CMS.Seeds.Docs.create(source, attrs, owner, Ecto.UUID.generate())
      assert Repo.get!(ArticlePublic, page.id).slug == unquote(slug)

      assert {:ok, queue} = Queue.read(target)

      tab =
        Repo.get_by!(DocsTreeNode,
          collection_id: target.docs_collection_id,
          stage: :draft,
          type: :tab
        )

      assert {:ok, group} =
               CreateWorkspaceNode.execute(
                 target,
                 queue.tree_lock_version,
                 %{type: :group, title: "规则", parent_node_id: tab.node_id},
                 owner,
                 Ecto.UUID.generate()
               )

      mirror = %{
        article_id: page.id,
        source_community: source.slug,
        source_collection_id: source.docs_collection_id,
        parent_node_id: group.node_id
      }

      assert {:ok, _} =
               MirrorPage.execute(
                 target,
                 group.tree_revision,
                 mirror,
                 owner,
                 Ecto.UUID.generate()
               )

      assert {:ok, pending} = Queue.read(target)
      assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(target, owner)

      assert {:ok, _} =
               ReleaseQueue.execute(
                 target,
                 pending.queue_revision,
                 owner,
                 Ecto.UUID.generate(),
                 token
               )

      node =
        Repo.get_by!(DocsTreeNode,
          collection_id: target.docs_collection_id,
          stage: :draft,
          doc_id: page.id
        )

      assert {:ok, _} = DocCover.add_card(target, group.node_id, owner, Ecto.UUID.generate())
      assert {:ok, _} = DocCover.pin_doc(target, node.node_id, owner, Ecto.UUID.generate())
      binding = Repo.get_by!(ArticleBinding, community_id: target.id, article_id: page.id)
      original = Repo.get_by!(ArticleBinding, community_id: source.id, article_id: page.id)
      refute original.inner_id == binding.inner_id
      path = "/#{target.slug}/doc/#{binding.inner_id}/#{unquote(suffix)}"
      assert {:ok, %{href: ^path}} = CMS.DocTree.Query.read_public_node(target, node.node_id)

      assert {:ok, %{cards: [%{items: [%{href: ^path}]}], pinned_docs: [%{href: ^path}]}} =
               DocCover.read(target)

      editor = "/#{target.slug}/doc/editor?docId=#{page.id}"

      assert {:ok, %{cards: [%{items: [%{href: ^editor}]}], pinned_docs: [%{href: ^editor}]}} =
               DocCover.read(target, :dashboard, owner)
    end
  end

  test "未列出页从普通卡片移除，显式置顶使用集合与稳定节点直达", %{
    owner: owner,
    second: site
  } do
    {_, article, _, _} = mock_article(:doc, site, owner)
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :draft)
    assert {:ok, _} = DocCover.add_card(site, page.parent_node_id, owner, Ecto.UUID.generate())
    assert {:ok, _} = DocCover.pin_doc(site, page.node_id, owner, Ecto.UUID.generate())
    assert {:ok, %{cards: [%{items: [_]}]}} = DocCover.read(site)
    assert {:ok, queue} = Queue.read(site)

    assert {:ok, _} =
             UpdateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               page.node_id,
               %{unlisted: true},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = Queue.read(site)

    assert {:ok, _} =
             ReleaseQueue.execute(site, pending.queue_revision, owner, Ecto.UUID.generate())

    assert {:ok, %{tabs: []}} = CMS.DocTree.read_public(site)
    assert {:ok, %{doc_id: id}} = CMS.DocTree.Query.read_public_node(site, page.node_id)
    assert id == article.id

    href = "/#{site.slug}/doc?collection=cloud&node=#{page.node_id}"
    node_id = page.node_id

    assert {:ok, %{cards: [%{items: []}], pinned_docs: [%{node_id: ^node_id, href: ^href}]}} =
             DocCover.read(site)

    editor = "/#{site.slug}/doc/editor?docId=#{article.id}"

    assert {:ok, %{cards: [%{items: []}], pinned_docs: [%{href: ^editor}]}} =
             DocCover.read(site, :dashboard, owner)

    lord = Repo.get_by!(CommunityAdmin, user_id: owner.id, community_id: site.id)
    Repo.update!(Ecto.Changeset.change(lord, is_lord: true))
    {:ok, reader} = db_insert(:user)
    private = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    # 已发布的文档不能通过切换隐私设置转为私有，单独构造现有私有社区的成员边界。
    Repo.insert_all(
      "private_communities",
      [%{community_id: site.id, boundary: 1, operation_ref: Ecto.UUID.bingenerate()}],
      prefix: "cms"
    )

    Repo.insert_all(
      "private_community_members",
      [
        %{
          community_id: site.id,
          user_id: owner.id,
          opened_boundary: 1,
          opened_operation_ref: Ecto.UUID.bingenerate()
        }
      ],
      prefix: "cms"
    )

    grant = %{private | action: :grant, user_id: reader.id, boundary: 1}

    assert {:ok, %{receipt: %{"member_id" => member}}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), grant)

    assert {:error, _} = DocCover.read(site)
    assert {:error, _} = DocCover.read(site, :dashboard, nil)

    for actor <- [owner, reader] do
      assert {:ok, %{cards: [%{items: []}], pinned_docs: [%{node_id: ^node_id, href: ^href}]}} =
               DocCover.read(site, :public, actor)
    end

    assert {:ok, %{cards: [%{items: []}], pinned_docs: [%{href: ^editor}]}} =
             DocCover.read(site, :dashboard, owner)

    revoke = %{grant | action: :revoke, member_id: member, boundary: 2}
    assert {:ok, _} = CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoke)
    assert {:error, _} = DocCover.read(site, :public, reader)
    assert {:error, _} = DocCover.read(site, :dashboard, reader)
  end

  defp publish_group(community, group, title) do
    scope = %{
      community_id: community.id,
      collection_id: community.docs_collection_id,
      stage: :public,
      index: 0
    }

    tab = Ecto.UUID.generate()
    insert_node(scope, %{type: :tab, node_id: tab, title: "Docs"})
    insert_node(scope, %{type: :group, node_id: group, parent_node_id: tab, title: title})

    insert_node(scope, %{
      type: :link,
      node_id: Ecto.UUID.generate(),
      parent_node_id: group,
      title: title <> " link",
      href: "https://example.org"
    })
  end

  defp insert_node(scope, attrs) do
    Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, Map.merge(scope, attrs)))
  end
end
