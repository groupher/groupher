defmodule GroupherServer.Test.CMS.DocTree.CommentNoticeRecheckTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Performance}

  alias CMS.DocTree.Commands.{
    DeleteWorkspaceNode,
    Enqueue,
    PurgeWorkspaceTrash,
    ReleaseQueue,
    RestoreWorkspaceNode
  }

  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{ArticleWorkingCopy, CommandReceipt, DocsTreeNode}
  alias CMS.Outbox.Event, as: OutboxEvent
  alias EventHub.Model.Event

  setup do
    {community, doc, _, owner} = mock_article(:doc)
    {:ok, recipient} = db_insert(:user)

    assert {:ok, _} =
             Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :doc,
        doc.inner_id,
        mention_body(recipient),
        owner,
        Ecto.UUID.generate()
      )

    node =
      Repo.get_by!(DocsTreeNode,
        community_id: community.id,
        collection_id: community.docs_collection_id,
        stage: :draft,
        doc_id: doc.id
      )

    {:ok, queue} = Queue.read(community)

    %{
      community: community,
      owner: owner,
      node: node,
      comment: comment,
      queue: queue,
      recipient: recipient
    }
  end

  test "隐藏和恢复共同提交可恢复的原通知唤醒，回滚和同命令重放不重复登记", ctx do
    origin = origin!(ctx)
    assert {:ok, :pass} = run_outbox(handoff!(origin))

    assert {:ok, %{entries: [visible]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    command = Ecto.UUID.generate()

    assert {:error, {:interrupted, page_id, outbox_id}} =
             Repo.transaction(fn ->
               assert {:ok, _} = hide(ctx, command)
               page = page!(ctx, operation!(command))
               job = handoff!(page)
               Repo.rollback({:interrupted, page.id, job.id})
             end)

    refute Repo.get_by(CommandReceipt, command_id: command)
    refute Repo.get(Event, page_id)
    refute Repo.get(OutboxEvent, outbox_id)

    {result, sql} =
      Performance.SqlCapture.capture("doc-comment", "hide-recheck", fn -> hide(ctx, command) end)

    assert {:ok, result} = result

    IO.inspect({length(sql.queries), sql.elapsedUs}, label: "Doc hide SQL {count, elapsed_us}")
    hide_wakeup = wakeup!(ctx, origin, operation!(command))
    assert {:ok, replay} = hide(ctx, command)
    assert replay.trash_action_id == result.trash_action_id
    assert wakeup!(ctx, origin, operation!(command)).id == hide_wakeup.id
    assert {:ok, :pass} = run_outbox(hide_wakeup)

    assert {:ok, %{entries: [%{id: id}]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    assert id == visible.id

    removal = release(ctx)
    assert {:ok, :pass} = run_outbox(wakeup!(ctx, origin, operation!(removal)))
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    {:ok, queue} = Queue.read(ctx.community)

    {:ok, item} =
      CMS.Articles.CommunityTrashQuery.get(ctx.community, ctx.owner, :doc, result.trash_action_id)

    restore_id = Ecto.UUID.generate()

    restore = fn ->
      RestoreWorkspaceNode.execute(
        ctx.community,
        queue.tree_lock_version,
        queue.queue_revision,
        result.trash_action_id,
        item.record_revision,
        :restore_original,
        nil,
        ctx.owner,
        restore_id
      )
    end

    assert {:ok, restored} = restore.()
    restored_wakeup = wakeup!(ctx, origin, operation!(restore_id))
    assert restored_wakeup.id != hide_wakeup.id
    assert {:ok, :pass} = run_outbox(restored_wakeup)

    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    assert {:ok, replayed} = restore.()
    assert replayed.tree_revision == restored.tree_revision
    assert wakeup!(ctx, origin, operation!(restore_id)).id == restored_wakeup.id

    enqueue_restored(ctx)
    republish = release(ctx)
    republished_wakeup = wakeup!(ctx, origin, operation!(republish))
    assert {:ok, :pass} = run_outbox(republished_wakeup)
    assert {:ok, :pass} = run_outbox(republished_wakeup)

    assert {:ok, %{entries: [current]}} =
             Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)

    assert current.id == visible.id
  end

  test "公开移除与永久清除继续唤醒同一发生，迟到原领取不新增消息", ctx do
    origin = origin!(ctx)
    assert {:ok, deleted} = hide(ctx, Ecto.UUID.generate())
    {:ok, queued} = Queue.read(ctx.community)
    release_id = Ecto.UUID.generate()

    release = fn ->
      ReleaseQueue.execute(ctx.community, queued.queue_revision, ctx.owner, release_id)
    end

    assert {:ok, _} = release.()
    released = wakeup!(ctx, origin, operation!(release_id))
    assert {:ok, _} = release.()
    assert wakeup!(ctx, origin, operation!(release_id)).id == released.id

    {:ok, queue} = Queue.read(ctx.community)
    purge_id = Ecto.UUID.generate()

    purge = fn ->
      PurgeWorkspaceTrash.execute(
        ctx.community,
        queue.queue_revision,
        deleted.trash_action_id,
        ctx.owner,
        purge_id
      )
    end

    assert {:ok, _} = purge.()
    purged = wakeup!(ctx, origin, operation!(purge_id))
    assert purged.id != released.id
    assert {:ok, _} = purge.()
    assert wakeup!(ctx, origin, operation!(purge_id)).id == purged.id

    original_job = handoff!(origin)
    assert {:ok, :pass} = run_outbox(purged)
    assert {:ok, :pass} = run_outbox(released)
    assert {:ok, :pass} = run_outbox(original_job)
    assert {:ok, :pass} = run_outbox(original_job)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.recipient.id, :mention, 10, nil)
  end

  defp hide(ctx, command) do
    DeleteWorkspaceNode.execute(
      ctx.community,
      ctx.queue.tree_lock_version,
      ctx.queue.queue_revision,
      ctx.node.node_id,
      nil,
      ctx.owner,
      command
    )
  end

  defp release(ctx) do
    {:ok, queue} = Queue.read(ctx.community)
    command = Ecto.UUID.generate()

    assert {:ok, _} =
             ReleaseQueue.execute(ctx.community, queue.queue_revision, ctx.owner, command)

    command
  end

  defp enqueue_restored(ctx) do
    article = ctx.comment.article_id

    work =
      Repo.get_by!(ArticleWorkingCopy,
        article_id: article,
        scope_type: :default,
        scope_id: article
      )

    {:ok, queue} = Queue.read(ctx.community)

    assert {:ok, _} =
             Enqueue.execute(
               ctx.community,
               queue.queue_revision,
               [%{article_id: article, default_revision: work.revision}],
               ctx.owner,
               Ecto.UUID.generate()
             )
  end

  defp operation!(command), do: Repo.get_by!(CommandReceipt, command_id: command).operation_ref

  defp origin!(ctx) do
    comment = Integer.to_string(ctx.comment.id)
    recipient = Integer.to_string(ctx.recipient.id)

    Repo.one!(
      from(e in Event,
        where:
          e.type == "post_comment_noticed" and
            fragment("?->>'comment_id' = ?", e.payload, ^comment) and
            fragment("?->>'recipient_id' = ?", e.payload, ^recipient)
      )
    )
  end

  defp page!(ctx, operation) do
    page = Repo.get_by!(Event, type: "post_comment_review_page", operation_ref: operation)
    assert page.payload["article_ref"] == ctx.comment.article_id
    assert page.payload["community_id"] == ctx.community.id
    assert page.payload["change_ref"] == operation
    page
  end

  defp wakeup!(ctx, origin, operation) do
    assert {:ok, :pass} = run_outbox(handoff!(page!(ctx, operation)))

    event =
      Repo.get_by!(Event,
        type: "post_comment_notice_rechecked",
        causation_id: origin.id,
        operation_ref: operation
      )

    assert event.payload["origin_ref"] == origin.id
    handoff!(event)
  end

  defp handoff!(event) do
    outbox =
      Repo.get_by!(OutboxEvent,
        event: "comment.inbox_delivery",
        resource_id: event.id,
        operation_ref: event.operation_ref
      )

    assert outbox.data["origin_ref"] == event.id
    outbox
  end

  defp run_outbox(outbox) do
    Jobs.CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => outbox.id},
      attempt: 1,
      max_attempts: 5
    })
  end

  defp mention_body(recipient) do
    ast = [
      %{
        "type" => "p",
        "id" => "doc-recheck",
        "children" => [
          %{"text" => "Hello "},
          %{
            "type" => "mention",
            "key" => "user:#{recipient.login}",
            "value" => recipient.login,
            "children" => [%{"text" => ""}]
          }
        ]
      }
    ]

    mock_body_bag(Jason.encode!(ast))
  end
end
