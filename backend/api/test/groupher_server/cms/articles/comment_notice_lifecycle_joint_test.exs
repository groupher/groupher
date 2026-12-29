defmodule GroupherServer.Test.CMS.Articles.CommentNoticeLifecycleJointTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, EventHub, Jobs, Messaging, Performance}
  alias CMS.Model.{BindingInstance, CommandReceipt}
  alias CMS.Outbox.Event, as: OutboxEvent
  alias EventHub.Model.Event
  alias Performance.SqlCapture

  for thread <- [:blog, :changelog] do
    test "真实 #{thread} 回收和恢复只恢复原已读消息，缺期限悬置首次资格" do
      {community, article, _, owner} = mock_article(unquote(thread))
      recipient = recipient!()
      old = comment_notice!(community, article, unquote(thread), owner, recipient)
      pending = comment_notice!(community, article, unquote(thread), owner, recipient)
      assert {:ok, :pass} = deliver(old)

      assert {:ok, %{entries: [%{id: old_id, read_ref: read_ref}]}} =
               Messaging.inbox_page(recipient.id, :mention, 10, nil)

      assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(recipient.id, read_ref)

      trash_id = Ecto.UUID.generate()

      {result, sql} =
        SqlCapture.capture("article-comment-lifecycle", "trash", fn ->
          CMS.Articles.trash_receipt(article, owner,
            community_id: community.id,
            command_id: trash_id
          )
        end)

      assert {:ok, item} = result

      IO.inspect({length(sql.queries), sql.elapsedUs},
        label: "article trash SQL {count, elapsed_us}"
      )

      assert {:ok, replay} =
               CMS.Articles.trash_receipt(article, owner,
                 community_id: community.id,
                 command_id: trash_id
               )

      assert replay.hash_id == item.hash_id

      trash_operation = operation!(trash_id)
      assert {:ok, :pass} = deliver(page!(article, trash_operation))
      assert {:ok, :pass} = deliver(recheck!(old, trash_operation))
      assert {:snooze, 3600} = deliver(pending)
      wait = Repo.get_by!(Event, type: "doc_comment_notice_deferred", causation_id: pending.id)
      refute wait.payload["expires_at"]
      assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)

      recover_id = Ecto.UUID.generate()

      assert {:ok, _} =
               CMS.Articles.restore_trashed_receipt(item.hash_id, owner,
                 community_id: community.id,
                 command_id: recover_id
               )

      recover_operation = operation!(recover_id)
      assert {:ok, :pass} = deliver(page!(article, recover_operation))
      assert {:ok, :pass} = deliver(recheck!(old, recover_operation))
      assert {:ok, :pass} = deliver(recheck!(old, recover_operation))
      assert {:snooze, 3600} = deliver(recheck!(pending, recover_operation))

      assert {:ok, %{entries: [%{id: ^old_id, read: true}]}} =
               Messaging.inbox_page(recipient.id, :mention, 10, nil)

      assert {:ok, removed} =
               CMS.Articles.trash_receipt(article, owner,
                 community_id: community.id,
                 command_id: Ecto.UUID.generate()
               )

      purge_id = Ecto.UUID.generate()

      assert {:ok, %{done: true}} =
               CMS.Articles.permanently_delete_trashed_receipt(removed.hash_id, owner,
                 community_id: community.id,
                 command_id: purge_id
               )

      purge_operation = operation!(purge_id)
      assert Repo.get!(BindingInstance, old.payload["scope_ref"]).closed_at
      assert {:ok, :pass} = deliver(recheck!(old, purge_operation))
      assert {:ok, :pass} = deliver(recheck!(pending, purge_operation))
      assert {:ok, :pass} = deliver(recheck!(pending, purge_operation))
      assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)
    end
  end

  test "真实 Blog 社区回收仅唤醒原站点，原镜像关闭后重建不能复活旧凭据" do
    {site, article, _, owner} = mock_article(:blog)
    {:ok, mirror} = mock_community(owner)

    {:ok, _} =
      CMS.Articles.mirror(mirror, article.id, [], owner, site, Ecto.UUID.generate())

    first = recipient!()
    second = recipient!()
    original = comment_notice!(site, article, :blog, owner, first)
    mirrored = comment_notice!(mirror, article, :blog, owner, second)
    assert {:ok, :pass} = deliver(original)
    assert {:ok, :pass} = deliver(mirrored)

    assert {:ok, %{entries: [%{id: mirror_id}]}} =
             Messaging.inbox_page(second.id, :mention, 10, nil)

    hide_id = Ecto.UUID.generate()
    assert {:ok, item} = CMS.hide_community_trash(mirror.slug, :blog, article.id, owner, hide_id)
    hide_operation = operation!(hide_id)
    page = page!(article, hide_operation)
    assert page.payload["community_id"] == mirror.id
    assert {:ok, :pass} = deliver(page)
    assert {:ok, :pass} = deliver(recheck!(mirrored, hide_operation))

    refute Repo.get_by(Event,
             type: "post_comment_notice_rechecked",
             operation_ref: hide_operation,
             causation_id: original.id
           )

    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(first.id, :mention, 10, nil)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(second.id, :mention, 10, nil)

    restore_id = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.restore_community_trash(
               mirror.slug,
               :blog,
               article.id,
               item.id,
               item.record_revision,
               owner,
               restore_id
             )

    restore_operation = operation!(restore_id)
    assert {:ok, :pass} = deliver(page!(article, restore_operation))
    assert {:ok, :pass} = deliver(recheck!(mirrored, restore_operation))

    assert {:ok, %{entries: [%{id: ^mirror_id}]}} =
             Messaging.inbox_page(second.id, :mention, 10, nil)

    close_id = Ecto.UUID.generate()
    assert {:ok, :done} = CMS.Articles.unmirror(mirror, article.id, owner, close_id)
    assert Repo.get!(BindingInstance, mirrored.payload["scope_ref"]).closed_at

    assert {:ok, _} =
             CMS.Articles.mirror(mirror, article.id, [], owner, site, Ecto.UUID.generate())

    close = recheck!(mirrored, operation!(close_id))
    assert {:ok, :pass} = deliver(close)
    assert {:ok, :pass} = deliver(close)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(second.id, :mention, 10, nil)
    assert {:ok, %{entries: [_]}} = Messaging.inbox_page(first.id, :mention, 10, nil)
  end

  test "真实 Changelog 社区审核解除只恢复原已确认消息" do
    {community, article, _, owner} = mock_article(:changelog)
    recipient = recipient!()
    {:ok, reviewer} = db_insert(:user)

    %CMS.Model.CommunityAdmin{}
    |> CMS.Model.CommunityAdmin.changeset(%{
      user_id: reviewer.id,
      community_id: community.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    origin = comment_notice!(community, article, :changelog, owner, recipient)
    assert {:ok, :pass} = deliver(origin)

    assert {:ok, %{entries: [%{id: original_id}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)

    target = "article:#{article.id}"
    scope = "community:#{community.id}"
    reject = Ecto.UUID.generate()
    assert {:ok, _} = CMS.decide_review_target(target, scope, :reject, reviewer, reject)
    reject_operation = operation!(reject)
    page = page!(article, reject_operation)
    assert page.payload["community_id"] == community.id
    assert {:ok, :pass} = deliver(page)
    assert {:ok, :pass} = deliver(recheck!(origin, reject_operation))
    assert {:ok, %{entries: []}} = Messaging.inbox_page(recipient.id, :mention, 10, nil)

    approve = Ecto.UUID.generate()
    assert {:ok, _} = CMS.decide_review_target(target, scope, :approve, reviewer, approve)
    assert {:ok, _} = CMS.decide_review_target(target, scope, :approve, reviewer, approve)
    approve_operation = operation!(approve)
    assert {:ok, :pass} = deliver(page!(article, approve_operation))
    assert {:ok, :pass} = deliver(recheck!(origin, approve_operation))
    assert {:ok, :pass} = deliver(recheck!(origin, approve_operation))

    assert {:ok, %{entries: [%{id: ^original_id}]}} =
             Messaging.inbox_page(recipient.id, :mention, 10, nil)
  end

  defp recipient! do
    {:ok, user} = db_insert(:user)

    assert {:ok, _} =
             Messaging.update_direct_preferences(user, Ecto.UUID.generate(), %{
               enabled: true,
               generation: 0
             })

    user
  end

  defp comment_notice!(community, article, thread, owner, recipient) do
    command = Ecto.UUID.generate()

    binding =
      Repo.get_by!(CMS.Model.ArticleBinding, article_id: article.id, community_id: community.id)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        thread,
        binding.inner_id,
        mention_body(recipient),
        owner,
        command
      )

    origin = Repo.get_by!(Event, type: "post_comment_noticed", operation_ref: operation!(command))
    assert origin.payload["comment_id"] == comment.id
    assert origin.payload["source_thread"] == to_string(thread)
    origin
  end

  defp operation!(command), do: Repo.get_by!(CommandReceipt, command_id: command).operation_ref

  defp page!(article, operation) do
    page = Repo.get_by!(Event, type: "post_comment_review_page", operation_ref: operation)
    assert page.payload["article_ref"] == article.id
    page
  end

  defp recheck!(origin, operation) do
    Repo.get_by!(Event,
      type: "post_comment_notice_rechecked",
      causation_id: origin.id,
      operation_ref: operation
    )
  end

  defp deliver(event) do
    outbox = Repo.get_by!(OutboxEvent, event: "comment.inbox_delivery", resource_id: event.id)
    assert outbox.data["origin_ref"] == event.id

    Jobs.CMSMentionNotifier.perform(%Oban.Job{
      args: %{"event_id" => outbox.id},
      attempt: 1,
      max_attempts: 5
    })
  end

  defp mention_body(recipient) do
    mock_body_bag(
      Jason.encode!([
        %{
          type: "p",
          id: "article-comment-life",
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
