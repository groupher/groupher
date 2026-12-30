defmodule GroupherServer.Test.Query.CMS.DocsCollections do
  use GroupherServer.TestMate

  alias CMS.Docs.Collections
  alias CMS.Model.{CommandReceipt, CommunityLifecycle, DocsTreeNode}
  alias Test.PassportFixture

  @collections """
  query DocsCollections($community: String!) {
    docsCollections(community: $community) {
      defaultCollectionId
      collections { id slug title }
    }
  }
  """

  @navigation """
  query DocsNavigation($community: String!, $collectionId: ID!) {
    docPublicTree(community: $community, collectionId: $collectionId) {
      tabs { groups { pages { id title unlisted } } }
    }
    docCover(community: $community, collectionId: $collectionId) {
      cards { id }
    }
  }
  """

  @public_node """
  query DocPublicNode($community: String!, $collectionId: ID!, $nodeId: ID!) {
    docPublicNode(community: $community, collectionId: $collectionId, nodeId: $nodeId) {
      id docId type href unlisted
    }
  }
  """

  @workspace """
  query WorkspaceNodes($community: String!, $collectionId: ID!) {
    docsWorkspaceTree(community: $community, collectionId: $collectionId) {
      treeRevision
      nodes { nodeId type hidden unlisted }
    }
  }
  """

  @create_node """
  mutation CreateWorkspaceNode($community: String!, $collectionId: ID!, $treeRevision: Int!,
    $parentNodeId: ID!, $input: DocsWorkspaceNodeInput!, $commandId: ID!) {
    createDocsWorkspaceNode(community: $community, collectionId: $collectionId,
      treeRevision: $treeRevision, parentNodeId: $parentNodeId, input: $input,
      commandId: $commandId) { nodeId treeRevision }
  }
  """

  @update_node """
  mutation UpdateWorkspaceNode($community: String!, $collectionId: ID!, $treeRevision: Int!,
    $nodeId: ID!, $patch: DocsWorkspaceNodePatchInput!, $commandId: ID!) {
    updateDocsWorkspaceNode(community: $community, collectionId: $collectionId,
      treeRevision: $treeRevision, nodeId: $nodeId, patch: $patch,
      commandId: $commandId) { treeRevision }
  }
  """

  @enqueue_navigation """
  mutation EnqueueDocsNavigation($community: String!, $collectionId: ID!, $treeRevision: Int!,
    $queueRevision: Int!, $nodeIds: [ID!]!, $commandId: ID!) {
    enqueueDocsNavigation(community: $community, collectionId: $collectionId,
      treeRevision: $treeRevision, queueRevision: $queueRevision,
      nodeIds: $nodeIds, commandId: $commandId) { queueRevision }
  }
  """

  @queue """
  query DocsNavigationQueue($community: String!, $collectionId: ID!) {
    docsPublishQueue(community: $community, collectionId: $collectionId) {
      revision
      articles { articleId }
      treeChanges { nodeId changeType }
    }
  }
  """

  @create """
  mutation CreateDocsCollection(
    $community: String!
    $slug: String!
    $title: String!
    $commandId: ID!
  ) {
    createDocsCollection(
      community: $community
      slug: $slug
      title: $title
      commandId: $commandId
    ) { id title slug }
  }
  """

  @set_default """
  mutation SetDefaultDocsCollection($community: String!, $collectionId: ID!, $commandId: ID!) {
    setDefaultDocsCollection(
      community: $community
      collectionId: $collectionId
      commandId: $commandId
    ) { id title slug }
  }
  """

  @add_card """
  mutation AddDocCoverCard($community: String!, $collectionId: ID!, $group: ID!, $commandId: ID!) {
    addDocCoverCard(
      community: $community
      collectionId: $collectionId
      groupNodeId: $group
      commandId: $commandId
    ) { id }
  }
  """

  test "显式导航入队复核双版本、授权和命令回执，只提交指定节点" do
    {site, article, _, owner} = mock_article(:doc)
    conn = simu_conn(:user, owner)
    scope = %{community: site.slug, collectionId: site.docs_collection_id}
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :public)

    group =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        node_id: page.parent_node_id,
        stage: :public
      )

    {:ok, [collection]} = Collections.list(site)
    href = "/#{site.slug}/doc?collection=#{collection.slug}&node=#{page.node_id}"
    {:ok, queue} = CMS.DocTree.Publish.Queue.read(site)

    {pin, tree} =
      create_navigation(conn, scope, queue.tree_lock_version, group.parent_node_id, %{
        type: "PIN",
        title: "Pinned page",
        href: href
      })

    {link, tree} =
      create_navigation(conn, scope, tree, group.node_id, %{
        type: "LINK",
        title: "Linked page",
        href: href
      })

    vars =
      Map.merge(scope, %{
        treeRevision: tree,
        queueRevision: queue.queue_revision,
        nodeIds: [pin],
        commandId: Ecto.UUID.generate()
      })

    assert_rejected(simu_conn(:guest), @enqueue_navigation, vars, "enqueueDocsNavigation", 4301)

    for invalid <- [
          %{vars | nodeIds: []},
          %{vars | nodeIds: [pin, pin]},
          %{vars | nodeIds: [pin, page.node_id]},
          %{vars | nodeIds: [pin, Ecto.UUID.generate()]},
          %{vars | treeRevision: tree - 1},
          %{vars | queueRevision: queue.queue_revision + 1}
        ] do
      assert %{"errors" => [_ | _]} = request(conn, @enqueue_navigation, invalid)
      refute Repo.get_by(CommandReceipt, command_id: invalid.commandId)
    end

    assert %{"data" => %{"docsPublishQueue" => %{"articles" => [], "treeChanges" => []}}} =
             request(conn, @queue, scope)

    assert %{"data" => %{"enqueueDocsNavigation" => %{"queueRevision" => revision}}} =
             result =
             request(conn, @enqueue_navigation, vars)

    assert revision == queue.queue_revision + 1
    assert request(conn, @enqueue_navigation, vars) == result
    assert_single_receipt(vars)

    assert_rejected(
      conn,
      @enqueue_navigation,
      %{vars | nodeIds: [link]},
      "enqueueDocsNavigation",
      4530
    )

    duplicate = %{vars | queueRevision: revision, commandId: Ecto.UUID.generate()}

    assert %{
             "errors" => [
               %{
                 "extensions" => %{
                   "code" => 4569,
                   "reasonCode" => "docs_navigation_already_queued"
                 }
               }
             ]
           } =
             request(conn, @enqueue_navigation, duplicate)

    refute Repo.get_by(CommandReceipt, command_id: duplicate.commandId)

    assert %{
             "data" => %{
               "docsPublishQueue" => %{
                 "revision" => ^revision,
                 "articles" => [],
                 "treeChanges" => [%{"nodeId" => ^pin, "changeType" => "UPSERT"}]
               }
             }
           } = request(conn, @queue, scope)

    next = %{vars | queueRevision: revision, nodeIds: [link], commandId: Ecto.UUID.generate()}

    assert %{"data" => %{"enqueueDocsNavigation" => %{"queueRevision" => second}}} =
             request(conn, @enqueue_navigation, next)

    assert second == revision + 1

    assert %{"data" => %{"docsPublishQueue" => %{"articles" => [], "treeChanges" => changes}}} =
             request(conn, @queue, scope)

    assert Enum.sort(Enum.map(changes, & &1["nodeId"])) == Enum.sort([pin, link])
  end

  test "导航目标未公开时返回安全 reasonCode，拒绝泄漏具体目标" do
    {site, article, _, owner} = mock_article(:doc)
    conn = simu_conn(:user, owner)
    scope = %{community: site.slug, collectionId: site.docs_collection_id}
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :public)
    {:ok, [collection]} = Collections.list(site)
    {:ok, queue} = CMS.DocTree.Publish.Queue.read(site)
    missing = Ecto.UUID.generate()
    href = "/#{site.slug}/doc?collection=#{collection.slug}&node=#{missing}"

    {link, tree} =
      create_navigation(conn, scope, queue.tree_lock_version, page.parent_node_id, %{
        type: "LINK",
        title: "Missing target",
        href: href
      })

    vars =
      Map.merge(scope, %{
        treeRevision: tree,
        queueRevision: queue.queue_revision,
        nodeIds: [link],
        commandId: Ecto.UUID.generate()
      })

    assert %{
             "errors" => [
               %{
                 "extensions" => %{
                   "code" => 4569,
                   "reasonCode" => "docs_navigation_target_missing"
                 }
               } = error
             ]
           } =
             request(conn, @enqueue_navigation, vars)

    refute Jason.encode!(error) =~ missing
    refute Repo.get_by(CommandReceipt, command_id: vars.commandId)
  end

  test "公开单点查询允许未列出页直达并拒绝隐藏、草稿及跨集合节点" do
    {site, article, _, _} = mock_article(:doc)
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :public)
    vars = %{community: site.slug, collectionId: site.docs_collection_id, nodeId: page.node_id}
    page = Repo.update!(DocsTreeNode.changeset(page, %{unlisted: true}))

    assert %{
             "data" => %{
               "docPublicNode" => %{
                 "id" => id,
                 "docId" => doc_id,
                 "type" => "PAGE",
                 "href" => href,
                 "unlisted" => true
               }
             }
           } = query(@public_node, vars)

    assert id == page.node_id
    assert doc_id == article.id
    assert String.starts_with?(href, "/#{site.slug}/doc/")
    assert %{"data" => %{"docPublicTree" => %{"tabs" => []}}} = query(@navigation, vars)

    {:ok, other} = Collections.create(site, %{title: "Other", slug: "other"})

    assert %{"data" => %{"docPublicNode" => nil}} =
             query(@public_node, %{vars | collectionId: other.docs_collection_id})

    assert %{"data" => %{"docPublicNode" => nil}} =
             query(@public_node, %{vars | nodeId: page.parent_node_id})

    Repo.update!(DocsTreeNode.changeset(page, %{hidden: true}))
    assert %{"data" => %{"docPublicNode" => nil}} = query(@public_node, vars)
  end

  test "未列出页的 Pin 保留集合和节点身份，公开单点查询定位同一篇文章" do
    {site, article, _, _} = mock_article(:doc)
    page = Repo.get_by!(DocsTreeNode, doc_id: article.id, stage: :public)

    group =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        node_id: page.parent_node_id,
        stage: :public
      )

    {:ok, collections} = Collections.list(site)
    collection = Enum.find(collections, &(&1.id == site.docs_collection_id))
    row = %{"targetKey" => "manual", "plannedNodeId" => page.node_id}
    index = %{trees: %{"manual" => %{community: site, slug: collection.slug}}}
    assert {:ok, href} = CMS.DocTree.Workflows.Import.References.href(row, index)

    Repo.update!(DocsTreeNode.changeset(page, %{unlisted: true}))

    Repo.insert!(
      DocsTreeNode.changeset(%DocsTreeNode{}, %{
        community_id: site.id,
        collection_id: site.docs_collection_id,
        stage: :public,
        type: :pin,
        node_id: Ecto.UUID.generate(),
        parent_node_id: group.parent_node_id,
        index: 0,
        title: page.title,
        href: href
      })
    )

    vars = %{community: site.slug, collectionId: site.docs_collection_id, nodeId: page.node_id}

    document = """
    query PinnedPage($community: String!, $collectionId: ID!, $nodeId: ID!) {
      docPublicTree(community: $community, collectionId: $collectionId) {
        tabs { groups { id } pins { href } }
      }
      docPublicNode(community: $community, collectionId: $collectionId, nodeId: $nodeId) {
        id docId type href unlisted
      }
    }
    """

    assert %{
             "data" => %{
               "docPublicTree" => %{"tabs" => [%{"groups" => [], "pins" => [%{"href" => ^href}]}]},
               "docPublicNode" => %{
                 "id" => node,
                 "docId" => doc,
                 "type" => "PAGE",
                 "unlisted" => true
               }
             }
           } = query(document, vars)

    assert doc == article.id
    assert node == page.node_id

    assert URI.decode_query(URI.parse(href).query) == %{
             "collection" => collection.slug,
             "node" => node
           }
  end

  test "工作区创建和更新 Page 时独立保存 unlisted 与 hidden" do
    {site, _, _, owner} = mock_article(:doc)
    conn = simu_conn(:user, owner)
    scope = %{community: site.slug, collectionId: site.docs_collection_id}

    assert %{"data" => %{"docsWorkspaceTree" => %{"treeRevision" => revision, "nodes" => nodes}}} =
             request(conn, @workspace, scope)

    group = Enum.find(nodes, &(&1["type"] == "GROUP"))
    assert group["unlisted"] == false

    attrs =
      Map.merge(scope, %{
        treeRevision: revision,
        parentNodeId: group["nodeId"],
        commandId: Ecto.UUID.generate(),
        input: %{type: "PAGE", title: "Direct page", unlisted: true, hidden: false}
      })

    assert %{"data" => %{"createDocsWorkspaceNode" => %{"nodeId" => node, "treeRevision" => rev}}} =
             request(conn, @create_node, attrs)

    assert_workspace_flags(conn, scope, node, false, true)

    assert %{"data" => %{"docPublicNode" => nil}} =
             query(@public_node, Map.put(scope, :nodeId, node))

    changed =
      Map.merge(scope, %{
        treeRevision: rev,
        nodeId: node,
        commandId: Ecto.UUID.generate(),
        patch: %{hidden: true}
      })

    assert %{"data" => %{"updateDocsWorkspaceNode" => %{"treeRevision" => next}}} =
             request(conn, @update_node, changed)

    assert_workspace_flags(conn, scope, node, true, true)

    assert %{"data" => %{"updateDocsWorkspaceNode" => %{"treeRevision" => _}}} =
             request(conn, @update_node, %{
               changed
               | treeRevision: next,
                 commandId: Ecto.UUID.generate(),
                 patch: %{unlisted: false}
             })

    assert_workspace_flags(conn, scope, node, true, false)
  end

  test "访客按公开集合列表选择目录和封面，修改默认入口后仍可直达原集合" do
    {first, first_doc, _, owner} = mock_article(:doc)
    conn = simu_conn(:user, owner)
    create = create_variables(first)

    assert %{"data" => %{"createDocsCollection" => cloud}} = request(conn, @create, create)
    assert %{"id" => cloud_id, "slug" => "cloud", "title" => "Cloud"} = cloud
    assert %{"data" => %{"createDocsCollection" => ^cloud}} = request(conn, @create, create)
    assert_single_receipt(create)

    {:ok, second} = Collections.target(first, cloud_id)
    {_, second_doc, _, _} = mock_article(:doc, second, owner)

    assert %{"data" => %{"docsCollections" => navigation}} =
             query(@collections, %{community: first.slug})

    assert navigation["defaultCollectionId"] == first.docs_collection_id

    assert [
             ^cloud,
             %{"id" => docs_id, "slug" => "docs", "title" => "Docs"}
           ] = navigation["collections"]

    assert docs_id == first.docs_collection_id

    group =
      Repo.get_by!(DocsTreeNode,
        community_id: first.id,
        collection_id: cloud_id,
        stage: :draft,
        type: :group
      )

    variables = %{
      community: first.slug,
      collectionId: cloud_id,
      group: group.node_id,
      commandId: Ecto.UUID.generate()
    }

    assert %{"data" => %{"addDocCoverCard" => %{"id" => card_id}}} =
             request(conn, @add_card, variables)

    assert_page(first, docs_id, first_doc, [])
    assert_page(first, cloud_id, second_doc, [%{"id" => card_id}])

    change = default_variables(first, cloud_id)

    assert %{"data" => %{"setDefaultDocsCollection" => ^cloud}} =
             request(conn, @set_default, change)

    assert %{"data" => %{"setDefaultDocsCollection" => ^cloud}} =
             request(conn, @set_default, change)

    assert_single_receipt(change)
    assert_default(first, cloud_id)

    assert_page(first, docs_id, first_doc, [])
    assert_page(first, cloud_id, second_doc, [%{"id" => card_id}])

    # 迟到的重试只恢复原回执，不能覆盖之后的默认入口。
    revert = default_variables(first, docs_id)

    assert %{"data" => %{"setDefaultDocsCollection" => %{"id" => ^docs_id}}} =
             request(conn, @set_default, revert)

    assert %{"data" => %{"setDefaultDocsCollection" => ^cloud}} =
             request(conn, @set_default, change)

    assert_default(first, docs_id)
    assert_page(first, cloud_id, second_doc, [%{"id" => card_id}])
  end

  test "普通登录用户需要队列配置权限，撤权后不能重放集合管理回执" do
    {community, _, _, _} = mock_article(:doc)
    {:ok, user} = db_insert(:user)
    {:ok, other} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    create = %{create_variables(community) | slug: "desktop", title: "Desktop"}
    change = default_variables(community, other.docs_collection_id)

    operations = [
      {@create, create, "createDocsCollection"},
      {@set_default, change, "setDefaultDocsCollection"}
    ]

    for {document, variables, field} <- operations do
      assert_rejected(simu_conn(:user, user), document, variables, field, 4616)
      refute Repo.get_by(CommandReceipt, command_id: variables.commandId)
    end

    assert_default(community, community.docs_collection_id)
    assert {:ok, [_, _]} = Collections.list(community)

    assert {:ok, _} =
             PassportFixture.grant_community(user, community.slug, %{
               "doc.queue.configure" => true
             })

    for {document, variables, field} <- operations do
      assert %{"data" => %{^field => %{"id" => _}}} =
               request(simu_conn(:user, user), document, variables)

      assert_single_receipt(variables)
    end

    assert_default(community, other.docs_collection_id)

    assert {:ok, _} =
             PassportFixture.grant_community(user, community.slug, %{
               "doc.queue.configure" => false
             })

    for {document, variables, field} <- operations do
      assert_rejected(simu_conn(:user, user), document, variables, field, 4616)
      assert_single_receipt(variables)
    end
  end

  test "访客和只读社区的管理员都不能创建集合或切换默认入口" do
    {community, _, _, owner} = mock_article(:doc)
    {:ok, other} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
    create = %{create_variables(community) | slug: "desktop", title: "Desktop"}
    change = default_variables(community, other.docs_collection_id)

    operations = [
      {@create, create, "createDocsCollection"},
      {@set_default, change, "setDefaultDocsCollection"}
    ]

    for {document, variables, field} <- operations do
      assert_rejected(simu_conn(:guest), document, variables, field, 4301)
    end

    Repo.get_by!(CommunityLifecycle, community_id: community.id)
    |> CommunityLifecycle.changeset(%{state: :read_only})
    |> Repo.update!()

    for {document, variables, field} <- operations do
      assert_rejected(simu_conn(:user, owner), document, variables, field, 4605)
      refute Repo.get_by(CommandReceipt, command_id: variables.commandId)
    end

    assert_default(community, community.docs_collection_id)
    assert {:ok, [_, _]} = Collections.list(community)
  end

  test "同社区重复 slug 被拒绝，复用命令 ID 修改意图也被拒绝" do
    {community, _, _, owner} = mock_article(:doc)
    conn = simu_conn(:user, owner)
    create = create_variables(community)
    assert %{"data" => %{"createDocsCollection" => cloud}} = request(conn, @create, create)

    duplicate = %{create | commandId: Ecto.UUID.generate(), title: "Duplicate"}
    assert_rejected(conn, @create, duplicate, "createDocsCollection", 4506)

    changed = %{create | slug: "desktop"}
    assert_rejected(conn, @create, changed, "createDocsCollection", 4530)
    assert_single_receipt(create)

    change = default_variables(community, cloud["id"])

    assert %{"data" => %{"setDefaultDocsCollection" => ^cloud}} =
             request(conn, @set_default, change)

    changed = %{change | collectionId: community.docs_collection_id}
    assert_rejected(conn, @set_default, changed, "setDefaultDocsCollection", 4530)
    assert_single_receipt(change)
    assert_default(community, cloud["id"])

    assert %{"data" => %{"docsCollections" => %{"collections" => [^cloud, %{"slug" => "docs"}]}}} =
             query(@collections, %{community: community.slug})
  end

  test "不能把外社区或未知集合设为默认入口" do
    {community, _, _, owner} = mock_article(:doc)
    {:ok, peer} = mock_community(owner)
    {:ok, peer} = Collections.ensure_default(peer)
    conn = simu_conn(:user, owner)

    for id <- [peer.docs_collection_id, Ecto.UUID.generate()] do
      variables = default_variables(community, id)
      assert_rejected(conn, @set_default, variables, "setDefaultDocsCollection", 4506)
      refute Repo.get_by(CommandReceipt, command_id: variables.commandId)
      assert_default(community, community.docs_collection_id)
      assert_default(peer, peer.docs_collection_id)
    end
  end

  test "外社区集合和未知集合都不能回退到本站默认目录或封面" do
    {community, _, _, owner} = mock_article(:doc)
    {:ok, peer} = mock_community(owner)
    {:ok, peer} = Collections.ensure_default(peer)

    for id <- [peer.docs_collection_id, Ecto.UUID.generate()] do
      response = query(@navigation, %{community: community.slug, collectionId: id})

      assert %{"data" => %{"docPublicTree" => nil, "docCover" => nil}, "errors" => errors} =
               response

      failures = for error <- errors, do: {error["path"], error["extensions"]["code"]}
      assert Enum.sort(failures) == [{["docCover"], 4581}, {["docPublicTree"], 4581}]
    end
  end

  test "公开目录和封面都要求显式集合参数" do
    {:ok, community} = mock_community()

    query_without_collection = """
    query DocsNavigation($community: String!) {
      docPublicTree(community: $community) { tabs { id } }
      docCover(community: $community) { cards { id } }
    }
    """

    assert %{"errors" => errors} = query(query_without_collection, %{community: community.slug})
    assert length(errors) == 2
    assert Enum.all?(errors, &String.contains?(&1["message"], "collectionId"))
  end

  @mirror """
  mutation MirrorDocsPage($community: String!, $collectionId: ID!, $treeRevision: Int!,
    $parentNodeId: ID!, $articleId: ID!, $sourceCommunity: String!, $sourceCollectionId: ID!, $commandId: ID!) {
    mirrorDocsPage(community: $community, collectionId: $collectionId, treeRevision: $treeRevision,
      parentNodeId: $parentNodeId, articleId: $articleId, sourceCommunity: $sourceCommunity,
      sourceCollectionId: $sourceCollectionId, commandId: $commandId) { nodeId articleId treeRevision }
  }
  """
  @impact """
  query DocsImpact($community: String!, $collectionId: ID!, $articleIds: [ID!]) {
    docsImpact(community: $community, collectionId: $collectionId, articleIds: $articleIds) {
      token public willBePublic articleIds locations
    }
  }
  """
  @release """
  mutation ReleaseDocsQueue($community: String!, $collectionId: ID!, $commandId: ID!,
    $queueRevision: Int!, $impactToken: String) {
    releaseDocsQueue(community: $community, collectionId: $collectionId, commandId: $commandId,
      queueRevision: $queueRevision, impactToken: $impactToken) { releaseId queueRevision }
  }
  """

  test "镜像在确认发布后才对访客可见，命令重放不会重复建页或发布" do
    {source, doc, _, owner} = mock_article(:doc)
    conn = simu_conn(:user, owner)
    {:ok, cloud} = Collections.create(source, %{slug: "cloud", title: "Cloud"})
    {_, existing, _, _} = mock_article(:doc, cloud, owner)
    target = %{community: source.slug, collectionId: cloud.docs_collection_id}

    group =
      Repo.get_by!(DocsTreeNode, collection_id: target.collectionId, stage: :draft, type: :group)

    {:ok, initial} = CMS.DocTree.Publish.Queue.read(cloud)

    vars =
      Map.merge(target, %{
        articleId: doc.id,
        parentNodeId: group.node_id,
        treeRevision: initial.tree_lock_version,
        sourceCommunity: source.slug,
        sourceCollectionId: source.docs_collection_id,
        commandId: Ecto.UUID.generate()
      })

    assert_rejected(simu_conn(:guest), @mirror, vars, "mirrorDocsPage", 4301)

    assert %{"data" => %{"mirrorDocsPage" => %{"articleId" => id, "nodeId" => node} = page}} =
             request(conn, @mirror, vars)

    assert id == doc.id
    assert %{"data" => %{"mirrorDocsPage" => ^page}} = request(conn, @mirror, vars)
    assert_single_receipt(vars)
    assert_page(cloud, target.collectionId, existing, [])

    assert %{"data" => %{"docsImpact" => %{"token" => token, "articleIds" => [^id]}}} =
             request(conn, @impact, target)

    assert is_binary(token)
    {:ok, pending} = CMS.DocTree.Publish.Queue.read(cloud)

    publish =
      Map.merge(target, %{queueRevision: pending.queue_revision, commandId: Ecto.UUID.generate()})

    assert_rejected(conn, @release, publish, "releaseDocsQueue", 4590)
    assert {:ok, ^pending} = CMS.DocTree.Publish.Queue.read(cloud)
    assert_page(cloud, target.collectionId, existing, [])
    confirmed = Map.merge(publish, %{commandId: Ecto.UUID.generate(), impactToken: token})

    assert %{"data" => %{"releaseDocsQueue" => %{"releaseId" => release}}} =
             request(conn, @release, confirmed)

    assert %{"data" => %{"releaseDocsQueue" => %{"releaseId" => ^release}}} =
             request(conn, @release, confirmed)

    assert_single_receipt(confirmed)

    assert %{"data" => %{"docPublicTree" => %{"tabs" => [%{"groups" => [%{"pages" => pages}]}]}}} =
             query(@navigation, target)

    assert length(pages) == 2
    assert Enum.any?(pages, &(&1["id"] == node))
    assert_page(source, source.docs_collection_id, doc, [])

    assert %{"data" => %{"docsImpact" => %{"token" => nil, "articleIds" => [^id]}}} =
             request(conn, @impact, Map.put(target, :articleIds, [id]))
  end

  defp create_navigation(conn, scope, revision, parent, input) do
    variables =
      Map.merge(scope, %{
        treeRevision: revision,
        parentNodeId: parent,
        input: input,
        commandId: Ecto.UUID.generate()
      })

    assert %{"data" => %{"createDocsWorkspaceNode" => %{"nodeId" => id, "treeRevision" => next}}} =
             request(conn, @create_node, variables)

    {id, next}
  end

  defp assert_workspace_flags(conn, scope, id, hidden, unlisted) do
    assert %{"data" => %{"docsWorkspaceTree" => %{"nodes" => nodes}}} =
             request(conn, @workspace, scope)

    assert %{"hidden" => ^hidden, "unlisted" => ^unlisted} =
             Enum.find(nodes, &(&1["nodeId"] == id))
  end

  defp create_variables(community) do
    %{community: community.slug, slug: "cloud", title: "Cloud", commandId: Ecto.UUID.generate()}
  end

  defp default_variables(community, id) do
    %{community: community.slug, collectionId: id, commandId: Ecto.UUID.generate()}
  end

  defp assert_single_receipt(variables) do
    assert [_] = Repo.all_by(CommandReceipt, command_id: variables.commandId)
  end

  defp assert_default(community, id) do
    assert %{"data" => %{"docsCollections" => %{"defaultCollectionId" => ^id}}} =
             query(@collections, %{community: community.slug})
  end

  defp assert_rejected(conn, document, variables, field, code) do
    assert %{"errors" => [%{"path" => [^field], "extensions" => %{"code" => ^code}}]} =
             request(conn, document, variables)
  end

  defp assert_page(community, collection_id, doc, cards) do
    page =
      Repo.get_by!(DocsTreeNode,
        community_id: community.id,
        collection_id: collection_id,
        stage: :public,
        doc_id: doc.id
      )

    assert %{
             "data" => %{
               "docCover" => %{"cards" => ^cards},
               "docPublicTree" => %{
                 "tabs" => [
                   %{
                     "groups" => [
                       %{"pages" => [%{"id" => id, "title" => title, "unlisted" => false}]}
                     ]
                   }
                 ]
               }
             }
           } = query(@navigation, %{community: community.slug, collectionId: collection_id})

    assert id == page.node_id
    assert title == page.title
  end

  defp query(document, variables) do
    request(simu_conn(:guest), document, variables)
  end

  defp request(conn, document, variables) do
    conn
    |> post("/graphql", query: document, variables: variables)
    |> json_response(200)
  end
end
