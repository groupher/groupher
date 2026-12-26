defmodule GroupherServer.Test.Query.Accounts.InboxCutoverTest do
  @moduledoc "真实关系写入与 EventHub 源事件交接，当前登录用户读取和确认站内展示。"

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Accounts, Messaging}
  alias Accounts.Fans.{Delivery, Fact}
  alias Accounts.Model.UserFollower
  alias Messaging.{NotificationAccess, NotificationScan}

  @list """
  query PagedNotifications($pagi: PagiInput!) {
    pagedNotifications(pagi: $pagi) {
      entries { id activityType actorCount read readRef }
      pending
      continuation
    }
  }
  """

  @summary """
  query ViewerMailbox {
    me { mailbox { isEmpty unreadTotalCount unreadMentionsCount unreadNotificationsCount } }
  }
  """

  @confirm """
  mutation MarkRead($reference: String!) {
    markRead(reference: $reference) { state affectedCount }
  }
  """

  @all """
  mutation MarkReadAll($operation: String!) {
    markReadAll(operationRef: $operation, type: NOTIFICATION) { state affectedCount }
  }
  """

  setup do
    {:ok, recipient} = db_insert(:user)
    {:ok, actor} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    %{owner: recipient, actor: actor, other: other, conn: simu_conn(:user, recipient)}
  end

  test "真实关注后服务端签发引用，跨人拒绝，重复确认保持未读准确", ctx do
    assert {:ok, revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    _ = deliver(ctx)
    assert {:ok, current, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert current == revision

    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(ctx.conn, @summary)

    assert %{
             "entries" => [
               %{"activityType" => "follow", "read" => false, "actorCount" => 1, "readRef" => ref}
             ],
             "pending" => false
           } =
             gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})

    assert is_binary(ref)
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.confirm_inbox(ctx.other, ref)

    assert %{"affectedCount" => 1, "state" => "COMPLETE"} =
             gq_mutation(ctx.conn, @confirm, %{reference: ref})

    assert %{"affectedCount" => 0} = gq_mutation(ctx.conn, @confirm, %{reference: ref})
    assert %{"mailbox" => %{"isEmpty" => true}} = gq_query(ctx.conn, @summary)
    assert {:ok, ^current, _} = NotificationAccess.authorize(ctx.owner.id, [])
  end

  test "连续新增不重启扫描，原关系撤权立即拒绝旧续查和引用", ctx do
    owner = ctx.owner.id
    _ = deliver(ctx)
    _ = deliver(%{ctx | actor: ctx.other})
    assert {:ok, revision, _} = NotificationAccess.authorize(owner, [])
    authorize = &NotificationAccess.authorize(owner, &1)
    scan = &NotificationScan.page(owner, "notification", revision, 1, 1, &1, authorize)

    assert {:ok, %{pending: true, entries: [], continuation: cursor}} = scan.(nil)
    {:ok, third} = db_insert(:user)
    _ = deliver(%{ctx | actor: third})

    assert {:ok, %{pending: false, entries: [%{actor_count: 2, read_ref: ref}]}} =
             scan.(cursor)

    assert {:ok, %{state: :complete, affected_count: 1}} = Accounts.confirm_inbox(ctx.owner, ref)
    assert {:ok, %{unread_total_count: 1}} = Accounts.inbox_summary(ctx.owner)

    assert {:ok, %{pending: true, continuation: next}} = scan.(nil)
    assert {:ok, _} = Accounts.unfollow_user(ctx.actor, ctx.owner)
    assert {:ok, current, _} = NotificationAccess.authorize(owner, [])
    assert current > revision
    assert {:error, :unavailable} = scan.(next)
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.confirm_inbox(ctx.owner, ref)

    assert {:ok, %{entries: [%{actor_count: 1, read: false}]}} =
             Accounts.inbox_page(ctx.owner, :notification, %GroupherServer.Pagi.Params.Cursor{
               first: 10
             })
  end

  test "同一来源失败回滚后可重新交付，迟到撤销不清除新关系", ctx do
    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.owner)
    row = Repo.get_by!(UserFollower, user_id: ctx.owner.id, follower_id: ctx.actor.id)
    key = Jason.encode!([row.id])
    source = Fact.source("user_followed", key)
    target = %{item_key: Delivery.target_key(ctx.owner.id)}
    wrong = %{item_key: Delivery.target_key(ctx.other.id)}

    assert {:error, {:failed, :invalid_source}} = Delivery.handle(source, wrong)

    assert {:error, :interrupted} =
             Repo.transaction(fn ->
               assert {:ok, :completed} = Delivery.handle(source, target)
               Repo.rollback(:interrupted)
             end)

    assert {:ok, %{unread_total_count: 0}} = Accounts.inbox_summary(ctx.owner)

    for _ <- 1..2 do
      assert {:ok, {:ok, :completed}} =
               Repo.transaction(fn -> Delivery.handle(source, target) end)
    end

    assert {:ok, %{unread_total_count: 1}} = Accounts.inbox_summary(ctx.owner)
    assert {:ok, _} = Accounts.unfollow_user(ctx.actor, ctx.owner)
    cancellation = Fact.source("user_unfollowed", key)
    refute row.id == deliver(ctx)

    for event <- [cancellation, source, cancellation] do
      assert {:ok, {:ok, :completed}} = Repo.transaction(fn -> Delivery.handle(event, target) end)
    end

    assert {:ok, %{entries: [%{actor_count: 1, read: false}]}} =
             Accounts.inbox_page(ctx.owner, :notification, %GroupherServer.Pagi.Params.Cursor{
               first: 10
             })

    assert {:ok, %{unread_total_count: 1}} = Accounts.inbox_summary(ctx.owner)
  end

  test "撤销原关系后即使任务未消费也拒绝旧引用，重建独立标读", ctx do
    first = deliver(ctx)

    %{"entries" => [%{"readRef" => ref}]} =
      gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})

    assert {:ok, _} = Accounts.unfollow_user(ctx.actor, ctx.owner)
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.confirm_inbox(ctx.owner, ref)
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(ctx.conn, @summary)
    assert %{"entries" => []} = gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})
    second = deliver(ctx)
    refute first == second
    operation = Ecto.UUID.generate()

    assert %{"affectedCount" => 1, "state" => "COMPLETE"} =
             gq_mutation(ctx.conn, @all, %{operation: operation})

    assert %{"affectedCount" => 1} = gq_mutation(ctx.conn, @all, %{operation: operation})
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(ctx.conn, @summary)
  end

  test "原扫描不可恢复时同一操作只返回已提交计数，剩余未读不变", ctx do
    _ = deliver(ctx)
    operation = Ecto.UUID.generate()
    now = DateTime.utc_now()

    # 只构造已清理扫描的待续收据；实际 500 条批次由 Messaging 原生回归覆盖。
    assert {1, _} =
             Repo.insert_all(
               "read_receipts",
               [
                 %{
                   recipient_id: ctx.owner.id,
                   operation_ref: Ecto.UUID.dump!(operation),
                   stream: "notification",
                   affected_count: 500,
                   scan_id: Ecto.UUID.dump!(Ecto.UUID.generate()),
                   after_message_id: 1,
                   inserted_at: now,
                   updated_at: now
                 }
               ],
               prefix: "messaging"
             )

    result = %{"state" => "PARTIAL", "affectedCount" => 500}
    assert gq_mutation(ctx.conn, @all, %{operation: operation}) == result
    assert gq_mutation(ctx.conn, @all, %{operation: operation}) == result

    assert {:ok, %{state: :partial, affected_count: 500}} =
             Accounts.confirm_all_inbox(ctx.owner, :notification, operation)

    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(ctx.conn, @summary)

    assert %{"state" => "COMPLETE", "affectedCount" => 0} =
             gq_mutation(simu_conn(:user, ctx.other), @all, %{operation: operation})
  end

  defp deliver(ctx) do
    assert {:ok, _} = Accounts.follow_user(ctx.actor, ctx.owner)
    follower = Repo.get_by!(UserFollower, user_id: ctx.owner.id, follower_id: ctx.actor.id)
    event = Fact.source("user_followed", Jason.encode!([follower.id]))

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn ->
               Delivery.handle(event, %{item_key: Delivery.target_key(ctx.owner.id)})
             end)

    follower.id
  end
end
