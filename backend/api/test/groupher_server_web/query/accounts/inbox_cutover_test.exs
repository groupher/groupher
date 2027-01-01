defmodule GroupherServer.Test.Query.Accounts.InboxCutoverTest do
  @moduledoc "真实关系写入与 EventHub 源事件交接，当前登录用户读取和确认站内展示。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, EventHub, Messaging, Performance}
  alias Accounts.Fans.{Delivery, Fact}
  alias Accounts.Model.UserFollower
  alias CMS.Model.{Article, CommunityAdmin}
  alias CMS.Outbox.Event
  alias Messaging.{NotificationAccess, NotificationRead, NotificationScan, NotificationStore}
  alias Performance.SqlCapture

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

  @profile """
  query ProfileMailbox($login: String!) {
    user(login: $login) {
      mailbox { unreadTotalCount unreadMentionsCount unreadNotificationsCount }
    }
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

  test "绑定隐藏与恢复后首页、摘要和旧引用使用当前可见性", _ctx do
    {community, article, _, owner} = mock_article(:post)
    conn = simu_conn(:user, owner)
    args = %{pagi: %{cursor: %{first: 10}}}

    event =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    assert {:ok, :captured} = Messaging.notify(:notify_admin_new_article, event)
    assert %{"entries" => [%{"id" => display, "readRef" => ref}]} = gq_query(conn, @list, args)

    assert {:ok, _} =
             CMS.hide_community_trash(
               community.slug,
               :post,
               article.id,
               owner,
               Ecto.UUID.generate()
             )

    assert_inbox_error(conn, @confirm, %{reference: ref})
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(conn, @summary)
    assert %{"entries" => []} = gq_query(conn, @list, args)

    trash = Repo.get_by!(CMS.Model.ArticleBindingTrash, article_id: article.id)

    assert {:ok, _} =
             CMS.restore_community_trash(
               community.slug,
               :post,
               article.id,
               trash.id,
               "1",
               owner,
               Ecto.UUID.generate()
             )

    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(conn, @summary)
    assert %{"entries" => [%{"id" => ^display}]} = gq_query(conn, @list, args)
  end

  test "邀请仅随时间到期后，首页和摘要仍返回同批关注", ctx do
    # 先投递关注，让邀请成为首页记录，旧游标才绑定邀请的到期时间。
    _ = deliver(ctx)
    {:ok, community} = mock_community(ctx.actor)
    request = create_admin_invite(community, ctx)
    expires = DateTime.add(DateTime.utc_now(:second), 4)
    Repo.update!(Ecto.Changeset.change(request, expires_at: expires))
    event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")
    assert {:ok, :created} = Messaging.notify(:community_admin_request, event)
    args = %{pagi: %{cursor: %{first: 10}}}

    assert %{"entries" => [%{"activityType" => nil}], "continuation" => cursor} =
             gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 1}}})

    assert is_binary(cursor)
    Process.sleep(max(0, DateTime.diff(expires, DateTime.utc_now(), :millisecond)) + 20)
    assert Repo.reload!(request).status == :pending
    assert_inbox_error(ctx.conn, @list, %{pagi: %{cursor: %{first: 1, after: cursor}}})
    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(ctx.conn, @summary)
    assert %{"entries" => [%{"activityType" => "follow"}]} = gq_query(ctx.conn, @list, args)
  end

  test "两类收件箱拒绝非法 cursor.first，省略时沿用默认值", ctx do
    for field <- ["pagedMentions", "pagedNotifications"] do
      query = "query MailboxSize($pagi: PagiInput!) { #{field}(pagi: $pagi) { entries { id } } }"
      assert %{"entries" => []} = gq_query(ctx.conn, query, %{pagi: %{cursor: %{}}})

      for invalid <- [0, 101, nil] do
        response =
          ctx.conn
          |> post("/graphql", query: query, variables: %{pagi: %{cursor: %{first: invalid}}})
          |> json_response(200)

        assert %{"errors" => [%{"extensions" => %{"code" => 4206}} | _]} = response
      end
    end
  end

  test "管理员首发、共同作者请求和关注共用列表，撤权后同一页的旧引用失效", ctx do
    {community, article, _, owner} = mock_article(:post)
    viewer = %{ctx | owner: owner, conn: simu_conn(:user, owner)}
    _ = deliver(viewer)
    _ = deliver_co_author(owner)

    event =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    assert {:ok, :captured} = Messaging.notify(:notify_admin_new_article, event)
    assert %{"mailbox" => %{"unreadTotalCount" => 3}} = gq_query(viewer.conn, @summary)

    {%{"entries" => entries}, sql} =
      SqlCapture.capture("inbox-graphql", "publication-mixed-page", fn ->
        gq_query(viewer.conn, @list, %{pagi: %{cursor: %{first: 10}}})
      end)

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({SqlCapture.counts(sql.queries), sql.elapsedUs}, label: sql.operation)
    end

    assert length(entries) == 3
    assert Enum.all?(entries, &is_binary(&1["readRef"]))

    publication_id =
      Repo.one!(
        from(n in "notice_facts",
          join: m in "messages",
          on: m.single_notice_id == n.id,
          where: n.recipient_id == ^owner.id and n.occurrence_type == "publication",
          select: m.id
        ),
        prefix: "messaging"
      )

    original = Enum.find(entries, &(to_string(&1["id"]) == to_string(publication_id)))
    suspend(community)
    assert_inbox_error(viewer.conn, @confirm, %{reference: original["readRef"]})
    assert %{"mailbox" => %{"unreadTotalCount" => 2}} = gq_query(viewer.conn, @summary)

    assert %{"entries" => remaining} =
             gq_query(viewer.conn, @list, %{pagi: %{cursor: %{first: 10}}})

    assert length(remaining) == 2
    refute Enum.any?(remaining, &(&1["id"] == original["id"]))
  end

  test "真实关注后服务端签发引用，跨人拒绝，重复确认保持未读准确", ctx do
    assert {:ok, revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    _ = deliver(ctx)
    assert {:ok, current, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert current == revision

    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(ctx.conn, @summary)

    assert %{
             "mailbox" => %{
               "unreadTotalCount" => 1,
               "unreadMentionsCount" => 0,
               "unreadNotificationsCount" => 1
             }
           } = gq_query(ctx.conn, @profile, %{login: ctx.other.login})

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
    authorize = NotificationAccess.scoped_authorizer(owner)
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

  test "重复撤销与重建后自动回收失效扫描，保留新引用和未读", ctx do
    writer = simu_conn(:user, ctx.actor)
    vars = %{login: ctx.owner.login}

    read = fn count ->
      assert %{"mailbox" => %{"unreadTotalCount" => ^count}} = gq_query(ctx.conn, @summary)
      assert {:ok, %{notification: ^count, mention: 0}} = NotificationRead.summary(ctx.owner.id)

      assert %{"entries" => entries, "pending" => false} =
               gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})

      entries
    end

    for _ <- 1..3 do
      assert %{"login" => _} = gq_mutation(writer, S.Social.m(:follow), vars)
      row = Repo.get_by!(UserFollower, user_id: ctx.owner.id, follower_id: ctx.actor.id)
      key = Jason.encode!([row.id])
      deliver_source(Fact.source("user_followed", key))
      assert [%{"read" => false, "readRef" => ref}] = read.(1)

      assert %{"affectedCount" => 1, "state" => "COMPLETE"} =
               gq_mutation(ctx.conn, @confirm, %{reference: ref})

      assert %{"affectedCount" => 0, "state" => "COMPLETE"} =
               gq_mutation(ctx.conn, @confirm, %{reference: ref})

      assert [%{"read" => true}] = read.(0)
      assert %{"login" => _} = gq_mutation(writer, S.Social.m(:undo_follow), vars)
      assert [] = read.(0)
      assert {:error, %{reason: :inbox_unavailable}} = Accounts.confirm_inbox(ctx.owner, ref)
      deliver_source(Fact.source("user_unfollowed", key))
      assert [] = read.(0)
    end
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

  test "GraphQL 混合收件箱分页、摘要、标读及撤权后重放", ctx do
    community = deliver_co_author(ctx.owner)
    deliver(ctx)

    {{first, second}, sql} =
      SqlCapture.capture("inbox-graphql", "coauthor-page", fn ->
        first = gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 1}}})
        assert %{"pending" => false, "continuation" => cursor} = first
        assert is_binary(cursor)
        second = gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 1, after: cursor}}})
        {first, second}
      end)

    assert %{"entries" => [entry], "continuation" => cursor} = first
    assert %{"entries" => [next], "continuation" => nil} = second
    {follows, requests} = Enum.split_with([entry, next], &(&1["activityType"] == "follow"))
    assert [%{"readRef" => follow_ref}] = follows
    assert [%{"readRef" => request_ref}] = requests
    assert is_binary(request_ref) and is_binary(follow_ref)
    assert Enum.count(sql.queries, &(&1.source == "article_co_author_requests")) in 1..4

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      account_lock =
        Enum.find_index(sql.queries, fn query ->
          query.source == "users" and String.contains?(query.normalizedSql, "FOR NO KEY UPDATE")
        end)

      community_lock =
        Enum.find_index(sql.queries, fn query ->
          query.source == "community_lifecycles" and
            String.contains?(query.normalizedSql, "FOR SHARE SKIP LOCKED")
        end)

      assert is_integer(account_lock) and is_integer(community_lock) and
               account_lock < community_lock
    end

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({SqlCapture.counts(sql.queries), sql.elapsedUs}, label: "GraphQL 两页 SQL")
    end

    {summary, summary_sql} =
      SqlCapture.capture("inbox-graphql", "coauthor-summary", fn ->
        gq_query(ctx.conn, @summary)
      end)

    assert %{"mailbox" => %{"unreadTotalCount" => 2}} = summary
    assert Enum.any?(summary_sql.queries, &(&1.source == "article_co_author_requests"))

    assert_inbox_error(simu_conn(:user, ctx.other), @confirm, %{reference: request_ref})
    assert %{"affectedCount" => 1} = gq_mutation(ctx.conn, @confirm, %{reference: follow_ref})
    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(ctx.conn, @summary)

    suspend(community)
    assert_inbox_error(ctx.conn, @confirm, %{reference: request_ref})
    assert_inbox_error(ctx.conn, @list, %{pagi: %{cursor: %{first: 1, after: cursor}}})
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(ctx.conn, @summary)

    assert {:ok, _} =
             CMS.Communities.Lifecycle.release_blocker(
               community.slug,
               :moderation_suspend,
               nil,
               operation_ref: Ecto.UUID.generate()
             )

    assert_inbox_error(ctx.conn, @confirm, %{reference: request_ref})
    assert_inbox_error(ctx.conn, @list, %{pagi: %{cursor: %{first: 1, after: cursor}}})
    assert %{"mailbox" => %{"unreadTotalCount" => 1}} = gq_query(ctx.conn, @summary)
    operation = Ecto.UUID.generate()
    receipt = %{"affectedCount" => 1, "state" => "COMPLETE"}

    {result, mark_sql} =
      SqlCapture.capture("inbox-graphql", "coauthor-mark-all", fn ->
        gq_mutation(ctx.conn, @all, %{operation: operation})
      end)

    assert result == receipt
    assert Enum.any?(mark_sql.queries, &(&1.source == "article_co_author_requests"))

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({SqlCapture.counts(summary_sql.queries), summary_sql.elapsedUs},
        label: "GraphQL 摘要 SQL"
      )

      IO.inspect({SqlCapture.counts(mark_sql.queries), mark_sql.elapsedUs},
        label: "GraphQL 批量标读 SQL"
      )
    end

    suspend(community)
    assert gq_mutation(ctx.conn, @all, %{operation: operation}) == receipt
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(ctx.conn, @summary)
  end

  test "GraphQL 待续操作遇社区撤权恢复后只重放部分终态", ctx do
    community = deliver_co_author(ctx.owner)
    deliver(ctx)

    assert %{"entries" => [_, _]} =
             gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})

    scan =
      from(s in "inbox_scans",
        where: s.recipient_id == ^ctx.owner.id and s.stream == "notification",
        select: %{id: s.id, versions: s.community_versions}
      )
      |> Repo.one!(prefix: "messaging")

    assert Map.has_key?(scan.versions, Integer.to_string(community.id))

    assert {1, _} =
             Repo.update_all(
               from(s in "inbox_scans", where: s.id == ^scan.id),
               [set: [state: "reading"]],
               prefix: "messaging"
             )

    # 扫描由真实 GraphQL 创建；仅模拟先前大批次已提交的收据。
    operation = Ecto.UUID.generate()
    now = DateTime.utc_now()

    assert {1, _} =
             Repo.insert_all(
               "read_receipts",
               [
                 %{
                   recipient_id: ctx.owner.id,
                   stream: "notification",
                   operation_ref: Ecto.UUID.dump!(operation),
                   affected_count: 500,
                   scan_id: scan.id,
                   after_message_id: 1,
                   inserted_at: now,
                   updated_at: now
                 }
               ],
               prefix: "messaging"
             )

    suspend(community)

    assert {:ok, _} =
             CMS.Communities.Lifecycle.release_blocker(
               community.slug,
               :moderation_suspend,
               nil,
               operation_ref: Ecto.UUID.generate()
             )

    receipt = %{"state" => "PARTIAL", "affectedCount" => 500}
    assert gq_mutation(ctx.conn, @all, %{operation: operation}) == receipt
    assert gq_mutation(ctx.conn, @all, %{operation: operation}) == receipt
    assert %{"mailbox" => %{"unreadTotalCount" => 2}} = gq_query(ctx.conn, @summary)
  end

  test "GraphQL 拒绝未知来源，不把缺证解释成空列表或未读零", ctx do
    deliver(ctx)

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               %{
                 recipient_id: ctx.owner.id,
                 actor_id: ctx.actor.id,
                 occurred_at: DateTime.utc_now(),
                 scope: {:shared, 0},
                 proof: :confirmed,
                 source: {:upvote, "1", :article, Ecto.UUID.generate()}
               }
             ])

    assert_inbox_error(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})
    assert_inbox_error(ctx.conn, @summary, %{})
    assert_inbox_error(ctx.conn, @all, %{operation: Ecto.UUID.generate()})
  end

  test "取消管理员邀请仅推进原收件人修订，回滚和重放不推进", ctx do
    {:ok, community} = mock_community(ctx.actor)

    assert {:ok, request} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               ctx.owner,
               :invite,
               %{},
               ctx.actor,
               Ecto.UUID.generate()
             )

    event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")
    assert {:ok, :created} = Messaging.notify(:community_admin_request, event)
    assert {:ok, revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert {:ok, actor_revision, _} = NotificationAccess.authorize(ctx.actor.id, [])

    assert %{"entries" => [%{"readRef" => reference}]} =
             gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})

    Repo.delete!(event)

    command_id = Ecto.UUID.generate()
    next_revision = revision + 1

    cancel = fn ->
      CMS.Communities.Admins.cancel(request.id, request.revision, ctx.actor, command_id)
    end

    assert {:error, :rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = cancel.()
               assert {:ok, ^next_revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
               Repo.rollback(:rollback)
             end)

    assert {:ok, ^revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert %{status: :pending, revision: 1} = Repo.reload!(request)

    {{:ok, cancelled}, sql} =
      SqlCapture.capture("inbox-graphql", "admin-cancel", cancel)

    assert cancelled.status == "cancelled"
    assert {:ok, ^next_revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert Enum.count(sql.queries, &(&1.source == "inbox_revisions")) == 1
    assert Enum.count(sql.queries, &(&1.source == "inbox_scans")) == 1

    {{:ok, ^cancelled}, replay_sql} =
      SqlCapture.capture("inbox-graphql", "admin-cancel-replay", cancel)

    refute Enum.any?(replay_sql.queries, &(&1.source in ["inbox_revisions", "inbox_scans"]))

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      locks =
        for query <- sql.queries, String.contains?(query.normalizedSql, "FOR UPDATE"), do: query

      assert Enum.map(locks, & &1.source) == [
               "communities",
               "users",
               "communities_admins",
               "community_admin_requests"
             ]

      assert Enum.at(locks, 1).normalizedSql =~ ~r/ORDER BY \w+\."id" FOR UPDATE/

      assert List.last(locks).sequence <
               Enum.find(sql.queries, &(&1.source == "inbox_revisions")).sequence

      IO.inspect(SqlCapture.counts(sql.queries), label: "管理员请求取消 SQL")
      IO.inspect(SqlCapture.counts(replay_sql.queries), label: "管理员请求取消重放 SQL")
    end

    assert {:ok, ^next_revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert {:ok, ^actor_revision, _} = NotificationAccess.authorize(ctx.actor.id, [])
    assert {:ok, :replayed} = Messaging.notify(:community_admin_request, event)
    assert {:ok, ^next_revision, _} = NotificationAccess.authorize(ctx.owner.id, [])
    assert_inbox_error(ctx.conn, @confirm, %{reference: reference})
    assert %{"entries" => []} = gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})
  end

  test "取消管理员申请批量失效创建时的 Lords", ctx do
    {:ok, community} = mock_community(ctx.actor)
    {:ok, former_lord} = db_insert(:user)
    {:ok, new_lord} = db_insert(:user)

    add_lord = fn user ->
      Repo.insert!(%CommunityAdmin{community_id: community.id, user_id: user.id, is_lord: true})
    end

    former_member = add_lord.(former_lord)

    assert {:ok, request} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               ctx.owner,
               :apply,
               %{},
               ctx.owner,
               Ecto.UUID.generate()
             )

    Repo.update!(Ecto.Changeset.change(former_member, is_lord: false))
    add_lord.(new_lord)

    revision = fn user ->
      assert {:ok, value, _} = NotificationAccess.authorize(user.id, [])
      value
    end

    affected = [ctx.actor, former_lord]
    unaffected = [ctx.owner, new_lord]
    expected = Enum.map(affected, &(revision.(&1) + 1))
    unchanged = Enum.map(unaffected, revision)

    {{:ok, _}, sql} =
      SqlCapture.capture("inbox-graphql", "admin-application-cancel", fn ->
        CMS.Communities.Admins.cancel(
          request.id,
          request.revision,
          ctx.owner,
          Ecto.UUID.generate()
        )
      end)

    assert Enum.map(affected, revision) == expected
    assert Enum.map(unaffected, revision) == unchanged
    assert Enum.count(sql.queries, &(&1.source == "inbox_revisions")) == 1
    assert Enum.count(sql.queries, &(&1.source == "inbox_scans")) == 1
  end

  test "接受和拒绝管理员请求均失效原收件人，旧投递和命令重放不推进", ctx do
    for {decision, permissions} <- [reject: nil, accept: %{}] do
      {:ok, community} = mock_community(ctx.actor)
      request = create_admin_invite(community, ctx)
      event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")
      assert {:ok, before, _} = NotificationAccess.authorize(ctx.owner.id, [])
      command_id = Ecto.UUID.generate()

      decide = fn ->
        CMS.Communities.Admins.decide(
          request.id,
          request.revision,
          decision,
          permissions,
          ctx.owner,
          command_id
        )
      end

      {{:ok, result}, sql} = SqlCapture.capture("admin-request", "#{decision}", decide)
      assert result.decision == to_string(decision)
      assert_inbox_access_update(sql)
      expected = before + 1
      assert {:ok, ^expected, _} = NotificationAccess.authorize(ctx.owner.id, [])
      assert {:ok, ^result} = decide.()
      assert {:ok, :replayed} = Messaging.notify(:community_admin_request, event)
      assert {:ok, ^expected, _} = NotificationAccess.authorize(ctx.owner.id, [])
    end
  end

  test "重建过期邀请会失效旧请求，迟到的旧创建事件不会投递", ctx do
    {:ok, community} = mock_community(ctx.actor)
    request = create_admin_invite(community, ctx)
    event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")

    Repo.update!(
      Ecto.Changeset.change(request, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    Repo.delete!(event)
    assert {:ok, before, _} = NotificationAccess.authorize(ctx.owner.id, [])

    {replacement, sql} =
      SqlCapture.capture("admin-request", "replace-expired", fn ->
        create_admin_invite(community, ctx)
      end)

    refute replacement.id == request.id
    assert %{status: :expired} = Repo.reload!(request)
    assert_inbox_access_update(sql)
    expected = before + 1

    {{:ok, :replayed}, replay_sql} =
      SqlCapture.capture("admin-request", "late-create-replay", fn ->
        Messaging.notify(:community_admin_request, event)
      end)

    refute Enum.any?(replay_sql.queries, &(&1.verb in ["INSERT", "UPDATE", "DELETE"]))

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      IO.inspect(SqlCapture.counts(replay_sql.queries), label: replay_sql.operation)
    end

    assert {:ok, ^expected, _} = NotificationAccess.authorize(ctx.owner.id, [])
  end

  test "仅有创建 Outbox 的旧请求缺少持久收件人证明", ctx do
    {:ok, community} = mock_community(ctx.actor)
    request = create_admin_invite(community, ctx)
    event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")

    wrong_recipient = %{event | data: Map.put(event.data, "recipient_id", ctx.actor.id)}

    assert {:error, :invalid_snapshot} =
             Messaging.notify(:community_admin_request, wrong_recipient)

    Repo.update!(Ecto.Changeset.change(request, original_recipient_ids: nil))

    assert {:error, :invalid_snapshot} = Messaging.notify(:community_admin_request, event)
    assert {:ok, before, _} = NotificationAccess.authorize(ctx.owner.id, [])

    assert {:error, _} =
             CMS.Communities.Admins.cancel(
               request.id,
               request.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert %{status: :pending, revision: 1} = Repo.reload!(request)
    assert {:ok, ^before, _} = NotificationAccess.authorize(ctx.owner.id, [])
  end

  test "混合分页与标读：旧 Lord 撤权和恢复均不复活旧引用", ctx do
    deliver(ctx)
    deliver_co_author(ctx.owner)
    {:ok, community} = mock_community(ctx.owner)

    assert {:ok, request} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               ctx.actor,
               :apply,
               %{},
               ctx.actor,
               Ecto.UUID.generate()
             )

    event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")
    assert {:ok, :created} = Messaging.notify(:community_admin_request, event)

    first_page = fn -> gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 1}}}) end

    assert {%{"entries" => [%{"readRef" => old_ref}], "continuation" => old_cursor}, page_sql} =
             SqlCapture.capture("admin-inbox", "mixed-first-page", first_page)

    assert is_binary(old_ref) and is_binary(old_cursor)
    assert Enum.any?(page_sql.queries, &(&1.source == "community_admin_requests"))

    assert %{"entries" => [_, _]} =
             gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 2, after: old_cursor}}})

    assert %{"mailbox" => %{"unreadTotalCount" => 3}} = gq_query(ctx.conn, @summary)
    assert_inbox_error(simu_conn(:user, ctx.other), @confirm, %{reference: old_ref})

    {restore, role_sql} = clear_seed_lord(community, ctx.owner)
    assert Enum.count(role_sql.queries, &(&1.source == "inbox_revisions")) == 1
    assert_inbox_error(ctx.conn, @confirm, %{reference: old_ref})
    assert %{"mailbox" => %{"unreadTotalCount" => 2}} = gq_query(ctx.conn, @summary)
    assert %{"entries" => [_, _]} = gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})

    assert {:ok, :checked} =
             Repo.transaction(fn ->
               GroupherServer.Passport.with_seed_root!(ctx.owner.id, fn ->
                 assert %{"mailbox" => %{"unreadTotalCount" => 3}} = gq_query(ctx.conn, @summary)
                 :checked
               end)
             end)

    assert {:error, :rollback} =
             Repo.transaction(fn ->
               member =
                 Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: ctx.owner.id)

               Repo.update!(
                 CommunityAdmin.changeset(member, %{permissions: %{"review.read" => true}})
               )

               assert %{"mailbox" => %{"unreadTotalCount" => 2}} = gq_query(ctx.conn, @summary)
               Repo.rollback(:rollback)
             end)

    {_, restore_sql} = SqlCapture.capture("admin-inbox", "lord-restore", restore)
    assert Enum.count(restore_sql.queries, &(&1.source == "inbox_revisions")) == 1
    assert_inbox_error(ctx.conn, @confirm, %{reference: old_ref})
    assert_inbox_error(ctx.conn, @list, %{pagi: %{cursor: %{first: 1, after: old_cursor}}})
    assert %{"entries" => [%{"readRef" => new_ref}]} = first_page.()
    assert %{"affectedCount" => 1} = gq_mutation(ctx.conn, @confirm, %{reference: new_ref})

    operation = Ecto.UUID.generate()

    {receipt, mark_sql} =
      SqlCapture.capture("admin-inbox", "mixed-mark-all", fn ->
        gq_mutation(ctx.conn, @all, %{operation: operation})
      end)

    assert receipt == %{"state" => "COMPLETE", "affectedCount" => 2}
    assert gq_mutation(ctx.conn, @all, %{operation: operation}) == receipt
    assert %{"mailbox" => %{"unreadTotalCount" => 0}} = gq_query(ctx.conn, @summary)

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      assert_inbox_lock_order(page_sql, "FOR NO KEY UPDATE", "community_lifecycles")

      for sql <- [role_sql, restore_sql] do
        assert_inbox_lock_order(sql, "FOR UPDATE", "communities_admins")
      end

      for sql <- [page_sql, role_sql, restore_sql, mark_sql] do
        IO.inspect(SqlCapture.counts(sql.queries), label: sql.operation)
      end
    end
  end

  test "核验创建人独立资格、请求过期和收件人缺证", ctx do
    {:ok, community} = mock_community(ctx.owner)

    assert {:ok, request} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               ctx.owner,
               :apply,
               %{},
               ctx.owner,
               Ecto.UUID.generate()
             )

    event = Repo.get_by!(Event, resource_id: request.id, event: "community.admin_request")
    assert {:ok, :created} = Messaging.notify(:community_admin_request, event)
    clear_seed_lord(community, ctx.owner)

    page = fn -> gq_query(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}}) end
    assert %{"entries" => [%{"readRef" => ref}]} = page.()

    without_proof = Repo.update!(Ecto.Changeset.change(request, original_recipient_ids: nil))
    assert_inbox_error(ctx.conn, @summary, %{})
    assert_inbox_error(ctx.conn, @list, %{pagi: %{cursor: %{first: 10}}})
    assert_inbox_error(ctx.conn, @confirm, %{reference: ref})

    Repo.update!(
      Ecto.Changeset.change(without_proof,
        original_recipient_ids: request.original_recipient_ids,
        expires_at: DateTime.add(DateTime.utc_now(:second), -1)
      )
    )

    assert_inbox_error(ctx.conn, @confirm, %{reference: ref})
    assert_inbox_error(ctx.conn, @all, %{operation: Ecto.UUID.generate()})

    assert {:ok, %{status: :expired}} =
             CMS.Communities.Admins.Requests.Commands.Expire.execute(
               request.id,
               DateTime.utc_now()
             )

    assert %{"entries" => []} = page.()
    deliver(ctx)
    assert %{"entries" => [%{"activityType" => "follow", "readRef" => follow_ref}]} = page.()
    assert_inbox_error(ctx.conn, @all, %{operation: Ecto.UUID.generate()})
    assert %{"affectedCount" => 1} = gq_mutation(ctx.conn, @confirm, %{reference: follow_ref})
  end

  defp assert_inbox_lock_order(sql, account_lock, next_source) do
    account =
      Enum.find(
        sql.queries,
        &(&1.source == "users" and String.contains?(&1.normalizedSql, account_lock))
      )

    next =
      Enum.find(sql.queries, fn query ->
        query.source == next_source and String.contains?(query.normalizedSql, "FOR ")
      end)

    assert account && next && account.sequence < next.sequence

    if next_source == "community_lifecycles" do
      assert next.normalizedSql =~ "FOR SHARE SKIP LOCKED"
    else
      assert account.normalizedSql =~ ~r/ORDER BY \w+\."id" FOR/
    end
  end

  defp clear_seed_lord(community, lord) do
    alias CMS.ProductionSeed.{Privileges, Run}

    users = %{"adminDev" => lord.id}
    communities = %{"dev" => community.id}
    member = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: lord.id)

    expected = %{
      "dev" => %{
        "id" => member.id,
        "userId" => lord.id,
        "communityId" => community.id,
        "revision" => member.revision,
        "isLord" => true,
        "permissions" => member.permissions
      }
    }

    {{:ok, {:ok, :pass}}, sql} =
      SqlCapture.capture("admin-inbox", "lord-clear", fn ->
        Repo.transaction(fn ->
          assert {:ok, :pass} = Privileges.lock_owned!(users)
          assert {:ok, [_]} = Privileges.lock_admins!(users, communities)
          Privileges.clear_admins!(users, communities, expected)
        end)
      end)

    Repo.insert!(%Run{
      run_id: "inbox-" <> Ecto.UUID.generate(),
      status: "closed",
      database_name: Repo.config()[:database],
      expires_at: DateTime.utc_now(:second),
      manifest: %{"communityAdmins" => expected, "cleanupMode" => "retain"}
    })

    restore = fn ->
      assert {:ok, %{"dev" => %{"isLord" => true}}} =
               Repo.transaction(fn ->
                 assert {:ok, :pass} = Privileges.lock_owned!(users)
                 Privileges.provision_admins!(users, communities, %{}, [])
               end)
    end

    {restore, sql}
  end

  defp create_admin_invite(community, ctx) do
    assert {:ok, request} =
             CMS.Communities.Admins.Requests.Commands.Create.execute(
               community,
               ctx.owner,
               :invite,
               %{},
               ctx.actor,
               Ecto.UUID.generate()
             )

    request
  end

  defp assert_inbox_access_update(sql) do
    assert Enum.count(sql.queries, &(&1.source == "inbox_revisions")) == 1
    assert Enum.count(sql.queries, &(&1.source == "inbox_scans")) == 1

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      locks =
        for query <- sql.queries, String.contains?(query.normalizedSql, "FOR UPDATE"), do: query

      assert Enum.map(locks, & &1.source) == [
               "communities",
               "communities",
               "users",
               "communities_admins",
               "community_admin_requests"
             ]

      assert Enum.at(locks, 2).normalizedSql =~ ~r/ORDER BY \w+\."id" FOR UPDATE/

      assert List.last(locks).sequence <
               Enum.find(sql.queries, &(&1.source == "inbox_revisions")).sequence

      IO.inspect(SqlCapture.counts(sql.queries), label: sql.operation)
    end
  end

  defp assert_inbox_error(conn, query, variables) do
    response = conn |> post("/graphql", query: query, variables: variables) |> json_response(200)
    assert %{"errors" => [_ | _]} = response
    assert inspect(response["errors"]) =~ "inbox_unavailable"
  end

  defp deliver_co_author(subject) do
    {community, post, _, author} = mock_article(:post)

    assert {:ok, request} =
             CMS.Articles.CoAuthors.Commands.CreateRequest.execute(
               Repo.get!(Article, post.id),
               subject,
               :invite,
               %{"article.read_draft" => true},
               author,
               Ecto.UUID.generate()
             )

    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    community
  end

  defp suspend(community) do
    assert {:ok, _} =
             CMS.Communities.Lifecycle.apply_blocker(
               community.slug,
               %{blocker_type: :moderation_suspend, cause_code: "candidate_inbox"},
               operation_ref: Ecto.UUID.generate()
             )
  end

  defp deliver_source(source) do
    registry = EventHub.registry!()
    assert {:ok, _} = EventHub.handoff(registry, source.id, %{})

    item =
      Repo.get_by!(EventHub.Model.WorkItem, event_id: source.id, listener_key: "follow_notice")

    assert {:ok, claim} = EventHub.WorkItems.claim(item.id)
    assert {:ok, [%{status: :completed}]} = EventHub.Runner.run(registry, :follow_notice, [claim])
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
