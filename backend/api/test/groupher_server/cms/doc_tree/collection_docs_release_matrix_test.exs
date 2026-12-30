defmodule GroupherServer.CMS.DocTree.CollectionDocsReleaseMatrixTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Pagi
  alias Pagi.Params
  alias Helper.ORM.Pagi.Config
  alias CMS.Articles.{Effects, Pagination}
  alias CMS.Docs.{Collections, Impact}
  alias CMS.Docs.Commands.MirrorPage

  alias CMS.DocTree.Commands.{
    ApproveQueue,
    BeginEdit,
    ConfigureQueue,
    CreateWorkspaceNode,
    DeleteWorkspaceNode,
    Enqueue,
    PurgeWorkspaceTrash,
    ReleaseQueue,
    SaveQueue,
    UpdateWorkspaceNode
  }

  alias CMS.DocTree.Publication.{Notifications, Query}
  alias CMS.DocTree.Publish.{Queue, QueueRead}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    CommandReceipt,
    DocsPostPublishConflict,
    DocsPublicationNotification,
    DocsPublishApproval,
    DocsPublishApprovalArticle,
    DocsQueueArticle,
    DocsRelease,
    DocsTreeNode
  }

  alias CMS.Outbox.Event

  @moduletag sandbox_isolation: "REPEATABLE READ"

  test "候选、目录和审批策略分别使旧审批失效，重审后只发布最后一次封存的版本" do
    {site, doc, _, owner} = mock_article(:doc)
    original = Repo.get!(ArticlePublic, doc.id)
    enqueue_title(site, owner, doc.id, "First candidate")
    configure(site, owner, true)
    first = approve(site, owner)
    first_snapshot = approval_snapshot(first, doc.id)
    assert {:ok, preview} = Query.preview(site, owner, %{article_id: doc.id})
    versions = Jason.decode!(Jason.encode!(preview.versions))

    save_queue_title(site, owner, doc.id, "Second candidate")

    assert {:error, :docs_preview_changed} =
             Query.preview(site, owner, %{versions: versions, article_id: doc.id})

    assert_stale_approval(site, owner, original)
    second = approve(site, owner)
    refute approval_snapshot(second, doc.id) == first_snapshot

    page = node(site, doc.id, :draft)
    queue = queue!(site)

    assert {:ok, _} =
             UpdateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               page.node_id,
               %{title: "New position"},
               owner,
               Ecto.UUID.generate()
             )

    assert_stale_approval(site, owner, original)
    third = approve(site, owner)
    before_policy = queue!(site)
    configure(site, owner, false)
    assert queue!(site).queue_revision == before_policy.queue_revision
    assert_stale_approval(site, owner, original)

    assert {:error, :docs_self_approval_forbidden} =
             ApproveQueue.execute(site, before_policy.queue_revision, owner, Ecto.UUID.generate())

    configure(site, owner, true)
    assert_stale_approval(site, owner, original)
    final = approve(site, owner)
    assert {:ok, released} = release(site, owner)
    assert Repo.get!(DocsRelease, released.release_id).approval_id == final
    assert Repo.get!(ArticlePublic, doc.id).snapshot_id == approval_snapshot(final, doc.id)
    assert Repo.get!(ArticlePublic, doc.id).title == "Second candidate"
    assert node(site, doc.id, :public).title == "New position"

    for id <- [first, second, third, final] do
      assert Repo.get!(DocsPublishApproval, id).sealed
    end
  end

  test "只继续编辑默认副本不会替换已批准候选，发布后保留未提交的冲突内容" do
    {site, doc, _, owner} = mock_article(:doc)
    enqueue_title(site, owner, doc.id, "Approved title")
    configure(site, owner, true)
    approval_id = approve(site, owner)
    approved = approval_snapshot(approval_id, doc.id)
    before = queue!(site)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: doc.id, scope_type: :default)

    assert {:ok, edited} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               Repo.get!(Article, doc.id),
               site,
               work.id,
               %{title: "Later default only"},
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert queue!(site) == before
    assert {:ok, %{approval_status: :approved}} = QueueRead.read(site, owner)
    assert {:ok, published} = release(site, owner)
    assert Repo.get!(DocsRelease, published.release_id).approval_id == approval_id
    assert %{snapshot_id: ^approved, title: "Approved title"} = Repo.get!(ArticlePublic, doc.id)
    assert Repo.get!(ArticleWorkingCopy, work.id).title == "Later default only"

    conflict =
      Repo.get_by!(DocsPostPublishConflict,
        collection_id: site.docs_collection_id,
        article_id: doc.id
      )

    assert conflict.published_snapshot_id == approved
    assert conflict.default_revision == edited.revision
  end

  test "同一篇文章的另一集合发布后，旧审批不能覆盖新公开头或消费候选" do
    {x, doc, _, owner} = mock_article(:doc)
    {:ok, y} = Collections.create(x, %{slug: "cloud", title: "Cloud"})
    mirror_page(x, y, owner, doc.id)
    assert {:ok, _} = release(y, owner)

    enqueue_title(y, owner, doc.id, "Approved in Cloud")
    configure(y, owner, true)
    approval_id = approve(y, owner)
    old_snapshot = approval_snapshot(approval_id, doc.id)
    pending = queue!(y)
    member = Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: doc.id)

    enqueue_title(x, owner, doc.id, "New in Desktop")
    assert {:ok, _} = release(x, owner)
    current = Repo.get!(ArticlePublic, doc.id)
    assert current.title == "New in Desktop"
    refute current.snapshot_id == old_snapshot

    assert {:error, :public_conflict} = release(y, owner)
    assert queue!(y) == pending
    assert Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: doc.id) == member
    assert Repo.get!(ArticlePublic, doc.id) == current
    assert approval_snapshot(approval_id, doc.id) == old_snapshot
  end

  test "审批通知逆序重投只保留各自的事实，不恢复已失效的审批" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, peer} = Collections.create(site, %{slug: "peer", title: "Peer"})
    enqueue_title(site, owner, doc.id, "Before approval")
    configure(site, owner, true)
    approval_id = approve(site, owner)
    approved_queue = queue!(site)
    save_queue_title(site, owner, doc.id, "After approval")
    pending_queue = queue!(site)

    events = Repo.all_by(Event, event: "docs.approval_status", resource_id: approved_queue.id)
    assert length(events) == 2
    by_status = Map.new(events, &{&1.data["status"], &1})
    assert %{"approved" => approved, "pending" => pending} = by_status

    for event <- [pending, approved, pending, approved] do
      assert {:ok, :delivered} = Notifications.deliver(event)
    end

    notices =
      Repo.all_by(DocsPublicationNotification,
        user_id: owner.id,
        collection_id: site.docs_collection_id
      )

    assert MapSet.new(notices, &{&1.event_id, &1.status, &1.queue_revision}) ==
             MapSet.new([
               {approved.id, "approved", approved_queue.queue_revision},
               {pending.id, "pending", pending_queue.queue_revision}
             ])

    assert length(notices) == 2
    assert {:ok, %{items: []}} = Notifications.read(peer, owner)
    assert {:ok, %{approval_status: :pending}} = QueueRead.read(site, owner)
    assert Repo.get!(DocsPublishApproval, approval_id).sealed
    assert queue!(site) == pending_queue
  end

  test "旧公开游标跳过已撤下的页面，迟到的缓存失效重投不会恢复公开头" do
    {site, first, _, owner} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, owner)
    {_, third, _, _} = mock_article(:doc, site, owner)

    config = %Config{
      api: :cursor,
      default_size: 1,
      max_size: 10,
      revision: 0,
      platform_hard_max: 100
    }

    filter = %{community: site.slug}
    head = %Params.Cursor{first: 1, config_revision: 0}

    assert {:ok, %{entries: [visible], page_info: %{end_cursor: cursor, has_next_page: true}}} =
             Pagination.page(:doc, filter, head, nil, config: config)

    remaining = Enum.reject([first, second, third], &(&1.id == visible.id))
    [removed, retained] = remaining
    old = Repo.get_by!(Event, event: "article.published", resource_id: removed.id)

    withdraw(site, owner, removed.id)
    command_id = Ecto.UUID.generate()
    assert {:ok, _} = release(site, owner, command_id)
    operation = Repo.get_by!(CommandReceipt, command_id: command_id).operation_ref

    removal =
      Repo.get_by!(Event,
        event: "article.visibility_changed",
        resource_id: removed.id,
        operation_ref: operation
      )

    assert Repo.get_by!(Event, event: "doc_tree.changed", operation_ref: operation)
    assert {:ok, %{registered: newest}} = Effects.dispatch(removal)
    assert {:ok, %{registered: older}} = Effects.dispatch(old)
    assert {:ok, %{registered: ^older}} = Effects.dispatch(old)
    assert {:ok, %{registered: ^newest}} = Effects.dispatch(removal)
    refute older.cdn == newest.cdn
    assert Repo.get!(Event, newest.cdn).data["snapshot_id"] == nil
    refute Repo.get(ArticlePublic, removed.id)

    assert {:ok, %{entries: [next], page_info: %{has_next_page: false}}} =
             Pagination.page(:doc, filter, %{head | after: cursor}, nil, config: config)

    assert next.id == retained.id

    refute Repo.get_by(DocsTreeNode,
             collection_id: site.docs_collection_id,
             stage: :public,
             doc_id: removed.id
           )
  end

  test "跨社区撤下后仍有公开位置时清理被拒绝，重新挂入沿用原绑定实例" do
    {source, doc, _, owner} = mock_article(:doc)
    {:ok, target} = mock_community(owner)
    {:ok, target} = Collections.ensure_default(target)
    mirror_page(source, target, owner, doc.id)
    assert {:ok, _} = release(target, owner)
    binding = Repo.get_by!(ArticleBinding, community_id: target.id, article_id: doc.id)
    instance = Repo.get_by!(BindingInstance, physical_binding_id: binding.id)
    public = Repo.get!(ArticlePublic, doc.id)
    path = %{community: target.slug, thread: :doc, inner_id: binding.inner_id}

    trash = withdraw(target, owner, doc.id)
    assert {:ok, _} = release(target, owner)
    assert {:error, %ErrorCat.Error{reason: :article_not_found}} = CMS.FrontDesk.article(path)
    queue = queue!(target)

    assert {:error, %ErrorCat.Error{reason: :docs_trash_in_use}} =
             PurgeWorkspaceTrash.execute(
               target,
               queue.queue_revision,
               trash.trash_action_id,
               owner,
               Ecto.UUID.generate()
             )

    assert queue!(target) == queue
    assert Repo.get!(ArticlePublic, doc.id) == public
    assert Repo.get!(BindingInstance, instance.id) == instance
    assert Repo.get!(ArticleBinding, binding.id) == binding

    mirror_page(source, target, owner, doc.id)
    assert {:ok, _} = release(target, owner)
    assert {:ok, %{id: id}} = CMS.FrontDesk.article(path)
    assert id == doc.id
    assert Repo.get!(BindingInstance, instance.id) == instance
    assert Repo.get!(ArticlePublic, doc.id) == public
  end

  defp queue!(site) do
    assert {:ok, queue} = Queue.read(site)
    queue
  end

  defp configure(site, owner, self_approval) do
    revision = queue!(site).approval_policy_revision

    assert {:ok, _} =
             ConfigureQueue.execute(
               site,
               revision,
               true,
               self_approval,
               owner,
               Ecto.UUID.generate()
             )
  end

  defp approve(site, owner) do
    revision = queue!(site).queue_revision

    assert {:ok, approved} =
             ApproveQueue.execute(site, revision, owner, Ecto.UUID.generate())

    assert {:ok, %{approval_status: :approved}} = QueueRead.read(site, owner)
    approved.approval_id
  end

  defp approval_snapshot(approval_id, article_id) do
    member =
      Repo.get_by!(DocsPublishApprovalArticle, approval_id: approval_id, article_id: article_id)

    member.snapshot_id
  end

  defp assert_stale_approval(site, owner, original) do
    pending = queue!(site)
    assert {:ok, %{approval_status: :pending}} = QueueRead.read(site, owner)
    command_id = Ecto.UUID.generate()
    assert {:error, :docs_approval_required} = release(site, owner, command_id)
    assert queue!(site) == pending
    assert Repo.get!(ArticlePublic, original.article_id) == original
    refute Repo.get_by(CommandReceipt, command_id: command_id)
  end

  defp enqueue_title(site, owner, id, title) do
    public = Repo.get!(ArticlePublic, id)

    assert {:ok, opened} =
             BeginEdit.execute(site, id, public.snapshot_id, owner, Ecto.UUID.generate())

    entries = [%{article_id: id, default_revision: opened.revision}]

    revision = queue!(site).queue_revision
    assert {:ok, _} = Enqueue.execute(site, revision, entries, owner, Ecto.UUID.generate())

    save_queue_title(site, owner, id, title)
  end

  defp save_queue_title(site, owner, id, title) do
    queue = queue!(site)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, _} =
             SaveQueue.execute(
               site,
               queue.queue_revision,
               id,
               copy.revision,
               %{title: title},
               owner,
               Ecto.UUID.generate()
             )
  end

  defp release(site, owner, command_id \\ Ecto.UUID.generate()) do
    assert {:ok, %{token: token}} = Impact.preview(site, owner)
    ReleaseQueue.execute(site, queue!(site).queue_revision, owner, command_id, token)
  end

  defp node(site, id, stage) do
    Repo.get_by!(DocsTreeNode, collection_id: site.docs_collection_id, stage: stage, doc_id: id)
  end

  defp withdraw(site, owner, id) do
    queue = queue!(site)

    assert {:ok, removed} =
             DeleteWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               queue.queue_revision,
               node(site, id, :draft).node_id,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    removed
  end

  defp mirror_page(source, target, owner, id) do
    group =
      Repo.get_by(DocsTreeNode,
        collection_id: target.docs_collection_id,
        stage: :draft,
        type: :group
      )

    parent =
      if group do
        group.node_id
      else
        tab = create_node(target, owner, %{type: :tab, title: "Docs"})

        group =
          create_node(target, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

        group.node_id
      end

    attrs = %{
      article_id: id,
      source_community: source.slug,
      source_collection_id: source.docs_collection_id,
      parent_node_id: parent
    }

    assert {:ok, _} =
             MirrorPage.execute(
               target,
               queue!(target).tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )
  end

  defp create_node(site, owner, attrs) do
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
end
