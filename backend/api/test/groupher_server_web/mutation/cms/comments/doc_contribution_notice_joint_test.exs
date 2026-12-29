defmodule GroupherServer.Test.Mutation.DocContributionNoticeJointTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias GroupherServer.{Analysis, CMS, EventHub, Jobs, Messaging, Performance}
  alias Analysis.Contribution.Model.UserContribute
  alias CMS.DocTree.Commands.{DeleteWorkspaceNode, Enqueue, ReleaseQueue, RestoreWorkspaceNode}
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{ArticleWorkingCopy, CommandReceipt, DocsTreeNode}
  alias CMS.Outbox.Event, as: OutboxEvent
  alias EventHub.Model.Event
  alias Performance.SqlCapture

  test "GraphQL 原评论和回复的贡献、提及原发生与公开恢复保持同一身份" do
    {community, doc, _, owner} = mock_article(:doc)
    {:ok, actor} = db_insert(:user)
    {:ok, recipient} = db_insert(:user)
    conn = simu_conn(:user, actor)

    assert {:ok, _} =
             Messaging.update_direct_preferences(recipient, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    body = mention_body(recipient)

    create = %{
      article: article_path(community, doc, :doc),
      body: body,
      commandId: Ecto.UUID.generate()
    }

    assert {:error, {:interrupt, comment_id, event_id, outbox_id}} =
             Repo.transact(fn ->
               {_result, comment} = write(conn, doc.id, :create_comment, create)
               origin = origin!(create.commandId, comment, recipient)
               assert count(actor) == 1
               Repo.rollback({:interrupt, comment.id, origin.id, outbox!(origin).id})
             end)

    refute Repo.get(Comment, comment_id)
    refute Repo.get(Event, event_id)
    refute Repo.get(OutboxEvent, outbox_id)
    refute Repo.get_by(CommandReceipt, command_id: create.commandId)
    assert count(actor) == 0

    {created, comment} = write(conn, doc.id, :create_comment, create)
    created_event = origin!(create.commandId, comment, recipient)
    assert {^created, ^comment} = write(conn, doc.id, :create_comment, create)
    assert origin!(create.commandId, comment, recipient).id == created_event.id
    assert count(actor) == 1

    reply = %{
      comment: comment_path(community, doc, :doc, comment),
      body: body,
      commandId: Ecto.UUID.generate()
    }

    {{replied, child}, sql} =
      SqlCapture.capture("doc-comment-joint", "reply", fn ->
        write(conn, doc.id, :reply_comment, reply)
      end)

    replied_event = origin!(reply.commandId, child, recipient)
    refute replied_event.id == created_event.id
    assert replied_event.payload["scope_ref"] == created_event.payload["scope_ref"]

    {{^replied, ^child}, replay_sql} =
      SqlCapture.capture("doc-comment-joint", "reply-replay", fn ->
        write(conn, doc.id, :reply_comment, reply)
      end)

    assert origin!(reply.commandId, child, recipient).id == replied_event.id
    assert count(actor) == 2
    assert Enum.any?(sql.queries, &contribution_write?/1)
    refute Enum.any?(replay_sql.queries, &contribution_write?/1)

    IO.inspect(
      Enum.map([sql, replay_sql], &{length(&1.queries), &1.elapsedUs}),
      label: "Doc reply/replay SQL {count, elapsed_us}"
    )

    assert {:ok, :pass} = deliver(created_event)
    assert {:ok, :pass} = deliver(created_event)

    assert {:ok, %{entries: [%{id: first_id}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)

    {action, removal} = remove_doc(community, doc, owner)
    recheck_doc(doc.id, community.id, removal, [created_event])
    assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)

    deadline = DateTime.to_unix(DateTime.utc_now()) + 7 * 86_400
    previous = Application.fetch_env(:groupher_server, :doc_mention_test_deadline)
    Application.put_env(:groupher_server, :doc_mention_test_deadline, deadline)
    on_exit(fn -> restore_deadline(previous) end)

    assert {:snooze, 3600} = deliver(replied_event)

    wait =
      Repo.get_by!(Event, type: "doc_comment_notice_deferred", causation_id: replied_event.id)

    assert wait.payload["expires_at"] == deadline

    republish = restore_doc(community, doc, owner, action)
    recheck_doc(doc.id, community.id, republish, [created_event, replied_event])

    assert {:ok, %{entries: entries}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    assert length(entries) == 2
    assert first_id in Enum.map(entries, & &1.id)
    assert count(actor) == 2
    assert {:ok, %{entries: []}} = Messaging.inbox_page(actor.id, :mention, 10, nil)
  end

  defp recheck_doc(article_id, community_id, operation, origins) do
    page = Repo.get_by!(Event, type: "post_comment_review_page", operation_ref: operation)
    assert page.payload["article_ref"] == article_id
    assert page.payload["community_id"] == community_id
    assert {:ok, :pass} = deliver(page)
    assert {:ok, :pass} = deliver(page)

    for origin <- origins do
      recheck =
        Repo.get_by!(Event,
          type: "post_comment_notice_rechecked",
          causation_id: origin.id,
          operation_ref: operation
        )

      assert {:ok, :pass} = deliver(recheck)
      assert {:ok, :pass} = deliver(recheck)
    end
  end

  defp write(conn, article_id, kind, variables) do
    result = gq_mutation(conn, S.Comment.m(kind), variables)

    {result,
     Repo.get_by!(Comment, article_id: article_id, inner_id: result["comment"]["innerId"])}
  end

  defp origin!(command_id, comment, recipient) do
    operation = operation!(command_id)
    origin = Repo.get_by!(Event, type: "post_comment_noticed", operation_ref: operation)
    assert origin.payload["comment_id"] == comment.id
    assert origin.payload["recipient_id"] == recipient.id
    assert origin.payload["source_thread"] == "doc"
    assert origin.payload["occurrence_ref"] == Integer.to_string(comment.id)
    assert is_binary(origin.payload["relation_ref"])
    assert outbox!(origin).data["origin_ref"] == origin.id
    origin
  end

  defp operation!(command_id) do
    Repo.get_by!(CommandReceipt, command_id: command_id).operation_ref
  end

  defp outbox!(event) do
    Repo.get_by!(OutboxEvent,
      event: "comment.inbox_delivery",
      resource_id: event.id,
      operation_ref: event.operation_ref
    )
  end

  defp deliver(event) do
    Jobs.CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => outbox!(event).id},
      attempt: 1,
      max_attempts: 5
    })
  end

  defp remove_doc(community, doc, owner) do
    node = Repo.get_by!(DocsTreeNode, community_id: community.id, stage: :draft, doc_id: doc.id)
    {:ok, queue} = Queue.read(community)

    assert {:ok, trashed} =
             DeleteWorkspaceNode.execute(
               community,
               queue.tree_lock_version,
               queue.queue_revision,
               node.node_id,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    {trashed.trash_action_id, release(community, owner)}
  end

  defp restore_doc(community, doc, owner, action) do
    {:ok, queue} = Queue.read(community)
    {:ok, item} = CMS.Articles.CommunityTrashQuery.get(community, owner, :doc, action)

    assert {:ok, _} =
             RestoreWorkspaceNode.execute(
               community,
               queue.tree_lock_version,
               queue.queue_revision,
               action,
               item.record_revision,
               :restore_original,
               nil,
               owner,
               Ecto.UUID.generate()
             )

    work =
      Repo.get_by!(ArticleWorkingCopy, article_id: doc.id, scope_type: :default, scope_id: doc.id)

    {:ok, queue} = Queue.read(community)
    entries = [%{article_id: doc.id, default_revision: work.revision}]

    assert {:ok, _} =
             Enqueue.execute(
               community,
               queue.queue_revision,
               entries,
               owner,
               Ecto.UUID.generate()
             )

    release(community, owner)
  end

  defp release(community, owner) do
    {:ok, queue} = Queue.read(community)
    command = Ecto.UUID.generate()
    assert {:ok, _} = ReleaseQueue.execute(community, queue.queue_revision, owner, command)
    operation!(command)
  end

  defp count(actor) do
    case Repo.get_by(UserContribute, user_id: actor.id, date: Helper.Datetime.today()) do
      nil -> 0
      contribution -> contribution.count
    end
  end

  defp contribution_write?(query) do
    query.source == "user_contributes" and query.verb in ["INSERT", "UPDATE"]
  end

  defp restore_deadline({:ok, value}) do
    Application.put_env(:groupher_server, :doc_mention_test_deadline, value)
  end

  defp restore_deadline(:error) do
    Application.delete_env(:groupher_server, :doc_mention_test_deadline)
  end

  defp mention_body(recipient) do
    mock_body_bag(
      Jason.encode!([
        %{
          type: "p",
          id: "doc-e64",
          children: [
            %{text: "Hello "},
            %{
              type: "mention",
              key: "user:#{recipient.login}",
              value: recipient.login,
              children: [%{text: ""}]
            }
          ]
        }
      ])
    )
  end
end
