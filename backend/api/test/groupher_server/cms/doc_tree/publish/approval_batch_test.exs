defmodule GroupherServer.CMS.DocTree.Publish.ApprovalBatchTest do
  @moduledoc "验证审批按锁定的队列副本批量冻结，失败整批回滚，重放保留原审批。"
  use GroupherServer.TestMate, async: false

  alias CMS.DocTree.Commands.{ApproveQueue, BeginEdit, ConfigureQueue, Enqueue, SaveQueue}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{ArticlePublic, ArticleSnapshot, ArticleWorkingCopy, DocsPublishApproval}
  alias CMS.Model.{DocsPublishApprovalArticle, DocsPublishApprovalContributor, DocsQueueArticle}

  test "单篇和两篇审批的查询数相同，按文章冻结独立副本并保留原批准人与贡献者" do
    single = prepare(1)
    batch = prepare(2)
    {_, one} = approve(single)
    {approval, two} = approve(batch)
    assert one > 0
    assert two == one
    assert {:ok, ^approval} = execute(batch)
    assert [sealed] = Repo.all_by(DocsPublishApproval, queue_id: batch.queue.id)
    assert sealed.sealed and sealed.id == approval.approval_id
    assert sealed.approved_by_id == batch.actor.id
    assert sealed.queue_revision == batch.queue.queue_revision
    assert sealed.approval_policy_revision == batch.queue.approval_policy_revision
    assert [%{user_id: id}] = Repo.all_by(DocsPublishApprovalContributor, approval_id: sealed.id)
    assert id == batch.actor.id
    members = Repo.all_by(DocsPublishApprovalArticle, approval_id: sealed.id)
    assert Enum.sort(Enum.map(members, & &1.article_id)) == Enum.sort(batch.ids)

    for member <- members do
      queued =
        Repo.get_by!(DocsQueueArticle, queue_id: batch.queue.id, article_id: member.article_id)

      copy = Repo.get!(ArticleWorkingCopy, queued.working_copy_id)
      snapshot = Repo.get!(ArticleSnapshot, member.snapshot_id)
      assert snapshot.article_id == member.article_id
      assert snapshot.source_working_copy_id == copy.id
      assert snapshot.source_revision == copy.revision
      assert snapshot.id != queued.source_snapshot_id
      assert snapshot.body_id != copy.body_id
      assert CMS.Articles.Body.document(snapshot) == CMS.Articles.Body.document(copy)
    end
  end

  test "审批事务回滚后无冻结快照或审批成员，原命令可重新执行" do
    ctx = prepare(2)
    before = snapshots(ctx)

    assert {:error, :abort} =
             Repo.transaction(fn ->
               assert {:ok, result} = execute(ctx)

               assert length(
                        Repo.all_by(DocsPublishApprovalArticle, approval_id: result.approval_id)
                      ) == 2

               Repo.rollback(:abort)
             end)

    assert snapshots(ctx) == before
    assert Repo.all_by(DocsPublishApproval, queue_id: ctx.queue.id) == []
    assert {:ok, queue} = Queue.read(ctx.site)
    assert queue == ctx.queue
    assert {:ok, result} = execute(ctx)
    assert {:ok, ^result} = execute(ctx)
  end

  test "队列内容变更后旧修订不能生成审批，重新批准只冻结当前副本" do
    ctx = prepare(2)
    id = hd(ctx.ids)
    member = Repo.get_by!(DocsQueueArticle, queue_id: ctx.queue.id, article_id: id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, _} =
             SaveQueue.execute(
               ctx.site,
               ctx.queue.queue_revision,
               id,
               copy.revision,
               %{title: "Updated for approval"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    before = snapshots(ctx)
    assert {:error, _} = execute(ctx)
    assert snapshots(ctx) == before
    assert Repo.all_by(DocsPublishApproval, queue_id: ctx.queue.id) == []
    assert {:ok, queue} = Queue.read(ctx.site)
    assert {:ok, result} = execute(%{ctx | queue: queue, command: Ecto.UUID.generate()})

    approved =
      Repo.get_by!(DocsPublishApprovalArticle, approval_id: result.approval_id, article_id: id)

    snapshot = Repo.get!(ArticleSnapshot, approved.snapshot_id)
    assert snapshot.source_revision == copy.revision + 1
    assert snapshot.title == "Updated for approval"
  end

  defp prepare(n) do
    {site, first, _, actor} = mock_article(:doc)

    ids =
      Enum.reduce(2..n//1, [first.id], fn _, ids ->
        {_, next, _, _} = mock_article(:doc, site, actor)
        [next.id | ids]
      end)

    {:ok, queue} = Queue.read(site)

    {:ok, _} =
      ConfigureQueue.execute(
        site,
        queue.approval_policy_revision,
        true,
        true,
        actor,
        Ecto.UUID.generate()
      )

    entries =
      for id <- Enum.sort(ids, :desc) do
        public = Repo.get!(ArticlePublic, id)

        {:ok, opened} =
          BeginEdit.execute(site, id, public.snapshot_id, actor, Ecto.UUID.generate())

        %{article_id: id, default_revision: opened.revision}
      end

    {:ok, _} = Enqueue.execute(site, queue.queue_revision, entries, actor, Ecto.UUID.generate())
    {:ok, queue} = Queue.read(site)
    %{site: site, actor: actor, ids: ids, queue: queue, command: Ecto.UUID.generate()}
  end

  defp execute(ctx) do
    ApproveQueue.execute(ctx.site, ctx.queue.queue_revision, ctx.actor, ctx.command)
  end

  defp snapshots(ctx) do
    Repo.all(from(s in ArticleSnapshot, where: s.article_id in ^ctx.ids, order_by: s.id))
  end

  defp approve(ctx) do
    ref = make_ref()
    owner = self()
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        ref,
        event,
        fn _, _, _, _ ->
          if self() == owner, do: send(owner, ref)
        end,
        nil
      )

    try do
      assert {:ok, approval} = execute(ctx)
      {approval, count_messages(ref, 0)}
    after
      :telemetry.detach(ref)
    end
  end

  defp count_messages(ref, count) do
    receive do
      ^ref -> count_messages(ref, count + 1)
    after
      0 -> count
    end
  end
end
