defmodule GroupherServer.Test.CMS.DocTree.ApprovedDefaultAlignmentTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}

  alias CMS.DocTree.Commands.{
    ApproveQueue,
    ConfigureQueue,
    CreateWorkspaceNode,
    Enqueue,
    ReleaseQueue
  }

  alias CMS.DocTree.Publish.{ContentState, Queue}

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, previous) end)
    :ok
  end

  test "审批后修改默认草稿的标题和正文，发布固定候选并保留新编辑及修订" do
    f = prepare_queue()
    approved = approve(f)
    pinned = Repo.get!(CMS.Model.ArticleSnapshot, approved.snapshot_id)
    assert {:ok, candidate} = ContentState.load(pinned)

    edited = save_default(f, "审批后草稿", "审批后正文")
    assert {:ok, unpublished} = ContentState.load(edited)
    refute unpublished.body.json == candidate.body.json
    assert {:ok, queue} = Queue.read(f.community)
    assert queue.latest_approval_id == approved.approval_id
    command_id = Ecto.UUID.generate()

    assert {:ok, released} =
             ReleaseQueue.execute(f.community, queue.queue_revision, f.actor, command_id)

    assert_published(f, approved, released)
    assert default_copy(f).id == edited.id
    assert default_copy(f).revision == edited.revision
    assert {:ok, ^unpublished} = ContentState.load(default_copy(f))
    refute conflict(f)
    refute Repo.get_by(CMS.Model.DocsQueueArticle, queue_id: queue.id, article_id: f.article.id)

    later = save_default(f, "发布后的继续编辑", "发布后的继续正文")
    assert {:ok, later_content} = ContentState.load(later)

    assert {:ok, ^released} =
             ReleaseQueue.execute(f.community, queue.queue_revision, f.actor, command_id)

    assert default_copy(f).revision == later.revision
    assert {:ok, ^later_content} = ContentState.load(default_copy(f))
    assert_published(f, approved, released)
    refute conflict(f)
  end

  test "固定候选的独立字段合入审批后草稿，保留草稿标题和正文" do
    f = prepare_queue()
    save_queue(f, %{subtitle: "已审批的副标题"})
    approved = approve(f)
    edited = save_default(f, "审批后草稿", "审批后正文")
    assert {:ok, unpublished} = ContentState.load(edited)

    assert {:ok, queue} = Queue.read(f.community)

    assert {:ok, released} =
             ReleaseQueue.execute(
               f.community,
               queue.queue_revision,
               f.actor,
               Ecto.UUID.generate()
             )

    assert_published(f, approved, released)
    default = default_copy(f)
    assert default.id == edited.id
    assert default.revision == edited.revision + 1
    assert default.title == edited.title
    assert {:ok, aligned} = ContentState.load(default)
    assert aligned.body == unpublished.body
    assert aligned.subtitle == "已审批的副标题"
    refute conflict(f)
  end

  test "候选和审批后草稿的同字段冲突保留草稿，并登记准确的冲突来源" do
    f = prepare_queue()
    save_queue(f, %{title: "已审批的标题"})
    approved = approve(f)
    edited = save_default(f, "审批后另一个标题", "审批后正文")
    assert {:ok, unpublished} = ContentState.load(edited)

    member =
      Repo.get_by!(CMS.Model.DocsQueueArticle, queue_id: f.queue.id, article_id: f.article.id)

    assert {:ok, queue} = Queue.read(f.community)

    assert {:ok, released} =
             ReleaseQueue.execute(
               f.community,
               queue.queue_revision,
               f.actor,
               Ecto.UUID.generate()
             )

    assert_published(f, approved, released)
    assert default_copy(f).revision == edited.revision
    assert {:ok, ^unpublished} = ContentState.load(default_copy(f))
    recorded = conflict(f)
    assert recorded.base_snapshot_id == member.source_snapshot_id
    assert recorded.published_snapshot_id == approved.snapshot_id
    assert recorded.default_revision == edited.revision
    assert recorded.community_id == f.community.id
    assert recorded.collection_id == f.community.docs_collection_id
  end

  defp prepare_queue do
    slug = "align-" <> Base.encode16(:crypto.strong_rand_bytes(9), case: :lower)
    assert {:ok, actor} = db_insert(:user, %{login: slug})
    assert {:ok, community} = mock_community(actor, %{slug: slug, aka: slug, title: slug})
    assert {:ok, community} = CMS.Docs.Collections.ensure_default(community)
    lord = Repo.get_by!(CMS.Model.CommunityAdmin, user_id: actor.id, community_id: community.id)
    Repo.update!(Ecto.Changeset.change(lord, is_lord: true))

    tab = create_node(community, actor, %{type: :tab, title: "Docs"})

    group =
      create_node(community, actor, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    page =
      create_node(community, actor, %{
        type: :page,
        title: "待审批的标题",
        parent_node_id: group.node_id
      })

    f = %{
      community: community,
      actor: actor,
      article: Repo.get!(CMS.Model.Article, page.article_id)
    }

    saved = save_default(f, "待审批的标题", "待审批的正文")
    assert {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               [%{article_id: f.article.id, default_revision: saved.revision}],
               actor,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(community)
    Map.put(f, :queue, queue)
  end

  defp create_node(community, actor, attrs) do
    assert {:ok, queue} = Queue.read(community)

    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               community,
               queue.tree_lock_version,
               attrs,
               actor,
               Ecto.UUID.generate()
             )

    node
  end

  defp approve(f) do
    assert {:ok, queue} = Queue.read(f.community)

    assert {:ok, _} =
             ConfigureQueue.execute(
               f.community,
               queue.approval_policy_revision,
               true,
               true,
               f.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(f.community)

    assert {:ok, approved} =
             ApproveQueue.execute(
               f.community,
               queue.queue_revision,
               f.actor,
               Ecto.UUID.generate()
             )

    Repo.get_by!(CMS.Model.DocsPublishApprovalArticle,
      approval_id: approved.approval_id,
      article_id: f.article.id
    )
  end

  defp save_default(f, title, body) do
    work = default_copy(f)

    assert {:ok, saved} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               f.article,
               f.community,
               work.id,
               %{title: title, body_bag: mock_body_bag(mock_rich_text(body))},
               work.revision,
               f.actor,
               Ecto.UUID.generate()
             )

    saved
  end

  defp save_queue(f, attrs) do
    member =
      Repo.get_by!(CMS.Model.DocsQueueArticle, queue_id: f.queue.id, article_id: f.article.id)

    work = Repo.get!(CMS.Model.ArticleWorkingCopy, member.working_copy_id)
    assert {:ok, queue} = Queue.read(f.community)

    assert {:ok, _} =
             CMS.DocTree.Commands.SaveQueue.execute(
               f.community,
               queue.queue_revision,
               f.article.id,
               work.revision,
               attrs,
               f.actor,
               Ecto.UUID.generate()
             )
  end

  defp assert_published(f, approved, result) do
    snapshot = Repo.get!(CMS.Model.ArticleSnapshot, approved.snapshot_id)
    public = Repo.get!(CMS.Model.ArticlePublic, f.article.id)
    assert public.snapshot_id == snapshot.id
    assert public.title == snapshot.title
    assert {:ok, candidate} = ContentState.load(snapshot)
    assert public.plain_text == candidate.body.plain_text
    release = Repo.get!(CMS.Model.DocsRelease, result.release_id)
    assert release.sealed
    assert release.approval_id == approved.approval_id

    assert Repo.get_by!(CMS.Model.DocsReleaseArticle,
             release_id: release.id,
             article_id: f.article.id
           ).snapshot_id == snapshot.id
  end

  defp default_copy(f) do
    Repo.get_by!(CMS.Model.ArticleWorkingCopy, article_id: f.article.id, scope_type: :default)
  end

  defp conflict(f) do
    Repo.get_by(CMS.Model.DocsPostPublishConflict, article_id: f.article.id)
  end
end
