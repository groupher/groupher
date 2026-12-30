defmodule GroupherServer.CMS.DocTree.ReleaseBatchIdentityTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  import Ecto.Query

  alias GroupherServer.Activity
  alias Activity.Model.DocLog
  alias CMS.Model.{ArticleStats, BindingInstance, CommandReceipt}
  alias CMS.Outbox.Event

  alias CMS.DocTree.Commands.{
    ApproveQueue,
    BeginEdit,
    ConfigureQueue,
    CreateWorkspaceNode,
    Enqueue,
    MoveWorkspaceNode,
    ReleaseQueue,
    SaveQueue
  }

  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticlePublic,
    DocsTreeNode,
    ArticleWorkingCopy,
    DocsPublishApprovalArticle,
    DocsQueueArticle,
    DocsReleaseArticle
  }

  test "同批首次发布与正文再发布分别按各自旧公开头标记，重放保持原状态" do
    {site, existing, _, owner} = mock_article(:doc)
    old = Repo.get!(ArticlePublic, existing.id)
    refute Repo.get!(Article, existing.id).is_edited

    group =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :draft,
        type: :group
      )

    assert {:ok, queue} = Queue.read(site)

    assert {:ok, fresh} =
             CreateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               %{type: :page, title: "First version", parent_node_id: group.node_id},
               owner,
               Ecto.UUID.generate()
             )

    work = Repo.get!(ArticleWorkingCopy, fresh.working_copy_id)

    assert {:ok, saved} =
             CMS.Articles.Commands.SaveWorkingCopy.execute(
               Repo.get!(Article, fresh.article_id),
               site,
               work.id,
               %{title: "First version", body_bag: mock_body_bag(mock_rich_text("New body"))},
               work.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, opened} =
             BeginEdit.execute(site, existing.id, old.snapshot_id, owner, Ecto.UUID.generate())

    entries = [
      %{article_id: fresh.article_id, default_revision: saved.revision},
      %{article_id: existing.id, default_revision: opened.revision}
    ]

    assert {:ok, _} =
             Enqueue.execute(site, queue.queue_revision, entries, owner, Ecto.UUID.generate())

    assert {:ok, pending} = Queue.read(site)
    member = Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: existing.id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, _} =
             SaveQueue.execute(
               site,
               pending.queue_revision,
               existing.id,
               copy.revision,
               %{body_bag: mock_body_bag(mock_rich_text("Revised body"))},
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, ready} = Queue.read(site)
    command = Ecto.UUID.generate()
    assert {:ok, result} = ReleaseQueue.execute(site, ready.queue_revision, owner, command)
    first = Repo.get!(Article, fresh.article_id)
    edited = Repo.get!(Article, existing.id)
    refute first.is_edited
    assert edited.is_edited
    public = Repo.get!(ArticlePublic, fresh.article_id)
    refute Repo.get!(ArticlePublic, existing.id).snapshot_id == old.snapshot_id

    assert {:ok, ^result} = ReleaseQueue.execute(site, ready.queue_revision, owner, command)
    assert Repo.get!(Article, fresh.article_id) == first
    assert Repo.get!(Article, existing.id) == edited

    operation = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    ids = Enum.sort([fresh.article_id, existing.id])

    logs =
      Repo.all(
        from(log in DocLog,
          where: log.operation_ref == ^operation and log.action == :published,
          order_by: log.operation_index,
          select: {log.article_id, log.operation_index}
        )
      )

    assert logs == Enum.with_index(ids)
    assert Repo.get_by!(ArticleStats, article_id: fresh.article_id, thread: :doc)

    assert [notification] =
             Repo.all(
               from(event in Event,
                 where:
                   event.operation_ref == ^operation and
                     event.event == "article.first_published_notification"
               )
             )

    instance =
      Repo.one!(
        from(i in BindingInstance,
          where:
            i.article_id == ^fresh.article_id and i.community_id == ^site.id and
              is_nil(i.closed_at)
        )
      )

    assert notification.resource_id == fresh.article_id
    assert notification.data["binding_instance_id"] == instance.id
    assert notification.data["snapshot_id"] == public.snapshot_id
    assert {:ok, _} = Ecto.UUID.cast(notification.data["occurrence_ref"])
  end

  test "逆序入队的多篇正文按文章身份匹配各自审批快照，发布重放不改变公开头" do
    {site, first, _, owner} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, owner)
    ids = Enum.sort([first.id, second.id], :desc)
    before = public_node_ids(site)
    assert {:ok, queue} = Queue.read(site)

    assert {:ok, _} =
             ConfigureQueue.execute(
               site,
               queue.approval_policy_revision,
               true,
               true,
               owner,
               Ecto.UUID.generate()
             )

    entries =
      for id <- ids do
        public = Repo.get!(ArticlePublic, id)

        assert {:ok, opened} =
                 BeginEdit.execute(site, id, public.snapshot_id, owner, Ecto.UUID.generate())

        %{article_id: id, default_revision: opened.revision}
      end

    assert {:ok, _} =
             Enqueue.execute(site, queue.queue_revision, entries, owner, Ecto.UUID.generate())

    for id <- ids do
      assert {:ok, pending} = Queue.read(site)
      member = Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: id)
      copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

      assert {:ok, _} =
               SaveQueue.execute(
                 site,
                 pending.queue_revision,
                 id,
                 copy.revision,
                 %{title: "Selected #{id}"},
                 owner,
                 Ecto.UUID.generate()
               )
    end

    assert {:ok, pending} = Queue.read(site)
    revision = pending.queue_revision
    assert {:ok, approval} = ApproveQueue.execute(site, revision, owner, Ecto.UUID.generate())
    command = Ecto.UUID.generate()
    assert {:ok, result} = ReleaseQueue.execute(site, revision, owner, command)
    assert {:ok, ^result} = ReleaseQueue.execute(site, revision, owner, command)

    assert public_node_ids(site) == before

    for id <- ids do
      approved =
        Repo.get_by!(DocsPublishApprovalArticle,
          approval_id: approval.approval_id,
          article_id: id
        )

      member = Repo.get_by!(DocsReleaseArticle, release_id: result.release_id, article_id: id)
      public = Repo.get!(ArticlePublic, id)
      assert public.snapshot_id == approved.snapshot_id
      assert member.snapshot_id == approved.snapshot_id
      assert public.title == "Selected #{id}"
      refute Repo.get_by(DocsQueueArticle, queue_id: pending.id, article_id: id)
    end
  end

  test "纯目录换序批量写入保留物理行和正文快照，重放不再次换序" do
    {site, first, _, owner} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, owner)
    before = public_node_ids(site)
    heads = Enum.map([first.id, second.id], &Repo.get!(ArticlePublic, &1))

    page =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :draft,
        doc_id: second.id
      )

    assert page.index > 0
    assert {:ok, queue} = Queue.read(site)

    assert {:ok, _} =
             MoveWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               page.node_id,
               page.parent_node_id,
               0,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, pending} = Queue.read(site)
    command = Ecto.UUID.generate()
    assert {:ok, result} = ReleaseQueue.execute(site, pending.queue_revision, owner, command)
    assert {:ok, ^result} = ReleaseQueue.execute(site, pending.queue_revision, owner, command)

    assert public_node_ids(site) == before
    assert Enum.map([first.id, second.id], &Repo.get!(ArticlePublic, &1)) == heads

    assert Repo.all(
             from(n in DocsTreeNode,
               where:
                 n.collection_id == ^site.docs_collection_id and n.stage == :public and
                   n.parent_node_id == ^page.parent_node_id and n.type == :page,
               order_by: n.index,
               select: n.doc_id
             )
           ) == [second.id, first.id]
  end

  defp public_node_ids(site) do
    Repo.all(
      from(n in DocsTreeNode,
        where: n.collection_id == ^site.docs_collection_id and n.stage == :public,
        select: {n.node_id, n.id}
      )
    )
    |> Map.new()
  end
end
