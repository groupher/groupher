defmodule GroupherServer.CMS.DocTree.GateDocsAccessMatrixTest do
  @moduledoc """
  用真实角色、集合和命令验证 Docs 的跨社区授权与撤权。

      公开路径 -> FrontDesk -> Gate 可见范围
      共同作者授权 -> D / Q -> 权限变更 -> 写入及重放
      站点权限 -> 预览 / 审批 / 发布 -> 结果读回
  """
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias Test.DocsPublicReadFixture
  alias CMS.Articles.CoAuthors.Commands.{CreateRequest, DecideRequest, UpdatePermissions}
  alias CMS.Articles.Commands.SaveWorkingCopy
  alias CMS.DocTree.DefaultCopy
  alias CMS.DocTree.Publication.Query
  alias CMS.DocTree.Publish.{Queue, QueueRead}

  alias CMS.DocTree.Commands.{
    ApproveQueue,
    BeginEdit,
    ConfigureQueue,
    Enqueue,
    QueueAccess,
    ReleaseQueue,
    RestoreSnapshot,
    SaveQueue,
    UpdateWorkspaceNode
  }

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticlePublic,
    ArticleReviewBlock,
    ArticleWorkingCopy,
    CommunityAdmin,
    DocsPublishApproval,
    DocsQueueArticle,
    DocsRelease,
    DocsTreeNode
  }

  @read %{"article.read_draft" => true}
  @edit Map.put(@read, "article.update", true)
  @preview %{"doc.queue.preview" => true}

  test "公开批读按社区和线程逐项过滤，保留有效路径及重复项的顺序" do
    {:ok, fixture} = DocsPublicReadFixture.two_sites()
    [doc, restricted] = fixture.docs
    [binding, blocked] = fixture.x_bindings
    [peer | _] = fixture.y_bindings
    {site, post, _, _} = mock_article(:post)
    post_binding = Repo.get_by!(ArticleBinding, community_id: site.id, article_id: post.id)
    hold(restricted.id)

    path = %{community: fixture.x.slug, thread: :doc, inner_id: binding.inner_id}
    peer_path = %{path | community: fixture.y.slug, inner_id: peer.inner_id}
    post_path = %{community: site.slug, thread: :post, inner_id: post_binding.inner_id}
    blocked_path = %{path | inner_id: blocked.inner_id}

    paths = [peer_path, path, blocked_path, post_path, %{path | thread: :unknown}, path]

    assert {:ok, []} = FrontDesk.article([])
    assert {:ok, [%{id: id}]} = FrontDesk.article([path])
    assert id == doc.id
    assert {:ok, results} = FrontDesk.article(paths)
    assert Enum.map(results, & &1.id) == [doc.id, post.id, doc.id]

    for hidden <- [peer_path, blocked_path] do
      assert {:error, %ErrorCat.Error{reason: :article_not_found}} = FrontDesk.article(hidden)
    end

    batch = List.flatten(List.duplicate([path, peer_path], 50))
    assert {:ok, visible} = FrontDesk.article(batch)
    assert Enum.map(visible, & &1.id) == List.duplicate(doc.id, 50)

    assert {:error, %ErrorCat.Error{reason: :batch_limit_exceeded}} =
             FrontDesk.article([blocked_path | batch])
  end

  test "Y 管理员获邀后读写共享 D，降为只读后拒绝 Q 保存及重放" do
    {x, doc, _, owner} = mock_article(:doc)
    {:ok, editor} = db_insert(:user)
    {:ok, y} = mock_community(editor)
    {:ok, y} = CMS.Docs.Collections.ensure_default(y)
    DocsPublicReadFixture.publish_peer(doc, y)
    article = Repo.get!(Article, doc.id) |> Repo.preload(:author)
    default = open_default(x, doc, owner)
    queue = enqueue(x, [default], owner)
    copy = queue_copy(queue, doc.id)

    assert {:error, _} = DefaultCopy.read(x, doc.id, editor)
    assert {:error, _} = DefaultCopy.read(y, doc.id, editor)
    assert {:error, _} = QueueAccess.read_member(x, doc.id, editor)

    member = invite(article, owner, editor)
    assert {:ok, %{working_copy: %{id: id}}} = DefaultCopy.read(y, doc.id, editor)
    assert id == default.id
    assert {:error, _} = save_default(article, x, default, editor, Ecto.UUID.generate())
    assert {:error, _} = QueueAccess.read_member(x, doc.id, editor)

    member = change_grant(article, member, owner, @edit)
    command = Ecto.UUID.generate()
    assert {:ok, saved} = save_default(article, y, default, editor, command)
    assert {:ok, %{working_copy: ^saved}} = DefaultCopy.read(x, doc.id, editor)

    assert {:error, %ErrorCat.Error{reason: :article_working_copy_revision_conflict}} =
             save_default(article, x, default, owner, Ecto.UUID.generate())

    assert {:ok, nil} = QueueAccess.read_member(y, doc.id, editor)
    assert {:ok, %{working_copy: ^copy}} = QueueAccess.read_member(x, doc.id, editor)

    assert {:error, %CMS.Gate.Decision{primary: %{reason: :permission_denied}}} =
             Query.preview(x, editor, article_id: doc.id)

    assert {:error, %CMS.Gate.Decision{primary: %{reason: :permission_denied}}} =
             Query.snapshots(x, editor, doc.id, %{})

    q_command = Ecto.UUID.generate()
    assert {:ok, result} = save_queue(x, queue, copy, editor, q_command)
    assert {:ok, ^result} = save_queue(x, queue, copy, editor, q_command)
    assert {:ok, current} = Queue.read(x)
    assert current.queue_revision == result.queue_revision
    updated = queue_copy(current, doc.id)
    assert updated.revision == result.working_copy_revision
    assert updated.title == "Queue edit"
    assert Repo.get!(ArticleWorkingCopy, default.id) == saved

    change_grant(article, member, owner, @read)
    assert {:ok, %{working_copy: ^saved}} = DefaultCopy.read(x, doc.id, editor)
    assert {:error, _} = save_default(article, x, saved, editor, Ecto.UUID.generate())
    assert {:error, _} = QueueAccess.read_member(x, doc.id, editor)

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             save_queue(x, queue, copy, editor, q_command)

    assert {:error, _} = save_queue(x, current, updated, editor, Ecto.UUID.generate())
    assert {:ok, ^current} = Queue.read(x)
    assert queue_copy(current, doc.id) == updated
  end

  test "清理后重新创建的 D 版本相同，旧副本 ID 无法写入新副本" do
    {site, doc, _, owner} = mock_article(:doc)
    article = Repo.get!(Article, doc.id)
    original = open_default(site, doc, owner)
    queue = enqueue(site, [original], owner)

    assert {:ok, _} =
             ReleaseQueue.execute(site, queue.queue_revision, owner, Ecto.UUID.generate())

    refute Repo.get(ArticleWorkingCopy, original.id)

    public = Repo.get!(ArticlePublic, doc.id)
    current = open_default(site, %{doc | snapshot_id: public.snapshot_id}, owner)
    refute current.id == original.id
    assert current.revision == original.revision

    assert {:error, :working_copy_not_found} =
             save_default(article, site, original, owner, Ecto.UUID.generate())

    assert Repo.get!(ArticleWorkingCopy, current.id) == current
    assert {:ok, saved} = save_default(article, site, current, owner, Ecto.UUID.generate())
    assert saved.revision == current.revision + 1
  end

  test "同社区空队列拒绝另一集合的 Q 保存和重放" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, sibling} = CMS.Docs.Collections.create(site, %{slug: "other", title: "Other"})
    {:ok, editor} = db_insert(:user)
    article = Repo.get!(Article, doc.id) |> Repo.preload(:author)
    member = invite(article, owner, editor)
    change_grant(article, member, owner, @edit)
    default = open_default(site, doc, owner)
    queue = enqueue(site, [default], owner)
    copy = queue_copy(queue, doc.id)
    command = Ecto.UUID.generate()
    assert {:ok, _} = save_queue(site, queue, copy, editor, command)
    assert {:ok, current} = Queue.read(site)
    assert {:ok, empty} = Queue.read(sibling)
    assert {:ok, nil} = QueueAccess.read_member(sibling, doc.id, editor)

    assert {:error, %ErrorCat.Error{reason: :command_id_conflict}} =
             save_queue(sibling, queue, copy, editor, command)

    assert {:error, :queue_member_not_found} =
             save_queue(sibling, empty, copy, editor, Ecto.UUID.generate())

    assert {:ok, ^empty} = Queue.read(sibling)
    assert {:ok, ^current} = Queue.read(site)
  end

  test "仅有预览或历史读取权时，队列与历史分别准入，均不能写入" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, reader} = db_insert(:user)
    admin = grant(site, reader, @preview)
    default = open_default(site, doc, owner)
    queue = enqueue(site, [default], owner)
    copy = queue_copy(queue, doc.id)

    assert {:ok, %{page: %{article_id: id}}} = Query.preview(site, reader, article_id: doc.id)
    assert id == doc.id
    assert {:ok, %{articles: [%{working_copy_id: work_id}]}} = QueueRead.read(site, reader)
    assert work_id == copy.id
    assert {:error, _} = QueueAccess.read_member(site, doc.id, reader)
    assert {:error, _} = Query.snapshots(site, reader, doc.id, %{})
    assert {:error, _} = save_queue(site, queue, copy, reader, Ecto.UUID.generate())

    replace_grant(admin, %{"doc.history.read" => true})

    assert {:ok, %{page: %{id: snapshot_id}}} =
             Query.snapshots(site, reader, doc.id, %{snapshot_id: doc.snapshot_id})

    assert snapshot_id == doc.snapshot_id

    assert {:error, _} =
             RestoreSnapshot.execute(
               site,
               doc.id,
               snapshot_id,
               default.id,
               default.revision,
               reader,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, default.id) == default
    assert {:error, _} = QueueRead.read(site, reader)
    assert {:error, _} = Query.preview(site, reader, article_id: doc.id)
    assert {:error, _} = DefaultCopy.read(site, doc.id, reader)
    assert {:error, _} = save_queue(site, queue, copy, reader, Ecto.UUID.generate())
    assert {:ok, ^queue} = Queue.read(site)
    assert queue_copy(queue, doc.id) == copy
  end

  test "仅有目录管理准入不能把公开页面改动写入队列" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, viewer} = db_insert(:user)
    assert {:ok, _} = CMS.Gate.access_check(viewer, :manage_docs, site)
    assert {:error, _} = CMS.Gate.access_check(viewer, :docs_queue_write, site)
    {:ok, queue} = Queue.read(site)

    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :draft,
        doc_id: doc.id
      )

    patch = %{title: "Changed page title"}

    assert {:error, _} =
             UpdateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               node.node_id,
               patch,
               viewer,
               Ecto.UUID.generate()
             )

    assert {:ok, ^queue} = Queue.read(site)
    assert Repo.get!(DocsTreeNode, node.id) == node

    assert {:ok, _} =
             UpdateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               node.node_id,
               patch,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, updated} = Queue.read(site)
    assert updated.queue_revision == queue.queue_revision + 1
    assert Repo.get!(DocsTreeNode, node.id).title == patch.title
  end

  test "审核限制下预览逐项过滤，整队读取及审批拒绝" do
    {site, allowed, _, owner} = mock_article(:doc)
    {_, blocked, _, _} = mock_article(:doc, site, owner)
    {:ok, reviewer} = db_insert(:user)
    grant(site, reviewer, Map.put(@preview, "doc.queue.approve", true))
    defaults = Enum.map([allowed, blocked], &open_default(site, &1, owner))
    queue = enqueue(site, defaults, owner)
    queue = require_approval(site, queue, owner)

    assert {:ok, %{articles: entries}} = QueueRead.read(site, reviewer)
    assert length(entries) == 2
    hold(blocked.id)

    assert {:ok, preview} = Query.preview(site, reviewer, article_id: allowed.id)
    assert preview.page.article_id == allowed.id
    refute Enum.any?(preview.nodes, &(&1.doc_id == blocked.id))

    assert {:error, :docs_publication_unavailable} =
             Query.preview(site, reviewer, article_id: blocked.id)

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} = QueueRead.read(site, reviewer)

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             ApproveQueue.execute(site, queue.queue_revision, reviewer, Ecto.UUID.generate())

    assert {:ok, ^queue} = Queue.read(site)

    refute Repo.get_by(DocsPublishApproval,
             queue_id: queue.id,
             queue_revision: queue.queue_revision
           )

    assert {:ok, %{articles: ^entries}} = QueueRead.read(site, owner)
  end

  test "自批回避、审批和发布权限独立，撤权后禁止发布及回执重放" do
    {site, doc, _, owner} = mock_article(:doc)
    {:ok, reviewer} = db_insert(:user)
    {:ok, publisher} = db_insert(:user)
    approve = Map.put(@preview, "doc.queue.approve", true)
    reviewer_grant = grant(site, reviewer, %{"doc.queue.approve" => true})
    publisher_grant = grant(site, publisher, %{"doc.queue.publish" => true})
    default = open_default(site, doc, owner)
    queue = enqueue(site, [default], owner)
    queue = require_approval(site, queue, owner)
    revision = queue.queue_revision

    assert {:error, :docs_self_approval_forbidden} =
             ApproveQueue.execute(site, revision, owner, Ecto.UUID.generate())

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             ApproveQueue.execute(site, revision, reviewer, Ecto.UUID.generate())

    reviewer_grant = replace_grant(reviewer_grant, approve)
    approval_id = Ecto.UUID.generate()
    assert {:ok, approval} = ApproveQueue.execute(site, revision, reviewer, approval_id)
    assert {:error, _} = ReleaseQueue.execute(site, revision, reviewer, Ecto.UUID.generate())
    assert {:error, _} = ApproveQueue.execute(site, revision, publisher, Ecto.UUID.generate())

    replace_grant(reviewer_grant, @preview)

    assert {:error, %ErrorCat.Error{reason: :command_result_unavailable}} =
             ApproveQueue.execute(site, revision, reviewer, approval_id)

    assert {:ok, approved} = Queue.read(site)
    assert approved.latest_approval_id == approval.approval_id

    publisher_grant = replace_grant(publisher_grant, @preview)
    command = Ecto.UUID.generate()

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             ReleaseQueue.execute(site, revision, publisher, command)

    assert {:ok, ^approved} = Queue.read(site)
    assert Repo.get!(ArticlePublic, doc.id).snapshot_id == doc.snapshot_id

    publisher_grant = replace_grant(publisher_grant, %{"doc.queue.publish" => true})
    assert {:ok, release} = ReleaseQueue.execute(site, revision, publisher, command)
    assert {:ok, ^release} = ReleaseQueue.execute(site, revision, publisher, command)
    assert {:ok, committed} = Queue.read(site)
    assert committed.public_release_id == release.release_id
    assert Repo.get!(DocsRelease, release.release_id).approval_id == approval.approval_id

    replace_grant(publisher_grant, @preview)

    assert {:error, %ErrorCat.Error{reason: :command_result_unavailable}} =
             ReleaseQueue.execute(site, revision, publisher, command)

    assert {:ok, ^committed} = Queue.read(site)
  end

  defp open_default(site, doc, owner) do
    {:ok, opened} =
      BeginEdit.execute(site, doc.id, doc.snapshot_id, owner, Ecto.UUID.generate())

    Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
  end

  defp enqueue(site, defaults, owner) do
    {:ok, queue} = Queue.read(site)
    entries = Enum.map(defaults, &%{article_id: &1.article_id, default_revision: &1.revision})

    {:ok, _} =
      Enqueue.execute(site, queue.queue_revision, entries, owner, Ecto.UUID.generate())

    {:ok, updated} = Queue.read(site)
    updated
  end

  defp queue_copy(queue, id) do
    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: id)
    Repo.get!(ArticleWorkingCopy, member.working_copy_id)
  end

  defp save_default(article, site, work, actor, command) do
    SaveWorkingCopy.execute(
      article,
      site,
      work.id,
      %{title: "Default edit"},
      work.revision,
      actor,
      command
    )
  end

  defp save_queue(site, queue, work, actor, command) do
    SaveQueue.execute(
      site,
      queue.queue_revision,
      work.article_id,
      work.revision,
      %{title: "Queue edit"},
      actor,
      command
    )
  end

  defp invite(article, owner, actor) do
    {:ok, request} =
      CreateRequest.execute(article, actor, :invite, @read, owner, Ecto.UUID.generate())

    {:ok, {_, member}} =
      DecideRequest.execute(
        article,
        request.id,
        request.revision,
        :accept,
        @read,
        actor,
        Ecto.UUID.generate()
      )

    member
  end

  defp change_grant(article, member, owner, permissions) do
    {:ok, updated} =
      UpdatePermissions.execute(
        article,
        member.id,
        member.revision,
        permissions,
        owner,
        Ecto.UUID.generate()
      )

    updated
  end

  defp grant(site, user, permissions) do
    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      community_id: site.id,
      user_id: user.id,
      permissions: permissions
    })
    |> Repo.insert!()
  end

  defp replace_grant(admin, permissions) do
    admin
    |> CommunityAdmin.changeset(%{permissions: permissions})
    |> Repo.update!()
  end

  defp require_approval(site, queue, owner) do
    {:ok, _} =
      ConfigureQueue.execute(
        site,
        queue.approval_policy_revision,
        true,
        false,
        owner,
        Ecto.UUID.generate()
      )

    {:ok, updated} = Queue.read(site)
    updated
  end

  defp hold(id) do
    Repo.insert!(%ArticleReviewBlock{
      article_id: id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })
  end
end
