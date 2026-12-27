defmodule GroupherServer.Test.Messaging.InboxEventCutoverTest do
  @moduledoc "真实 CMS 命令的首次发布和请求交接，核对唯一事实和重放。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, Messaging}
  alias GroupherServer.Passport
  alias Passport.Scope.GlobalGrant
  alias Accounts.Fans.{Delivery, Fact}
  alias Accounts.Model.UserFollower
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Articles.CoAuthors.Query, as: CoAuthorQuery
  alias CMS.DocTree.Commands.{DeleteWorkspaceNode, PurgeWorkspaceTrash, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticleCoAuthorRequest,
    ArticlePublic,
    ArticleSnapshot,
    CommunityAdmin,
    DocsTreeNode
  }

  alias CMS.Outbox.Event
  alias Messaging.{NotificationRead, NotificationRequest, NotificationSnapshot, NotificationStore}
  alias Messaging.{NotificationAccess, NotificationScan}
  alias GroupherServer.Performance.SqlCapture

  test "首发事务冻结独立发生与业务时间，重放只保留原名单" do
    {community, article, _, recipient} = mock_article(:post)

    event =
      Repo.get_by!(Event, resource_id: article.id, event: "article.first_published_notification")

    public = Repo.get!(ArticlePublic, article.id)
    assert {:ok, _, 0} = DateTime.from_iso8601(event.data["occurred_at"])
    assert event.data["occurred_at"] == DateTime.to_iso8601(public.published_at)
    assert {:ok, _} = Ecto.UUID.cast(event.data["occurrence_ref"])
    refute event.data["occurrence_ref"] == event.id
    article = Repo.get!(Article, article.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id)
    {:ok, other} = db_insert(:user)
    Repo.insert!(%CommunityAdmin{community_id: community.id, user_id: other.id})

    repeat = fn time, operation ->
      CMS.Articles.Effects.enqueue_first_publish_notification(
        article,
        community,
        snapshot,
        public.published_by_id,
        time,
        operation
      )
    end

    assert {:ok, {:ok, original}} =
             Repo.transaction(fn -> repeat.(public.published_at, event.operation_ref) end)

    assert original.id == event.id
    assert original.data == event.data
    refute other.id in original.data["notify_user_ids"]

    assert {:ok, {:error, :first_publication_identity_conflict}} =
             Repo.transaction(fn ->
               repeat.(DateTime.add(public.published_at, 1), event.operation_ref)
             end)

    assert {:ok, {:error, :first_publication_identity_conflict}} =
             Repo.transaction(fn -> repeat.(public.published_at, Ecto.UUID.generate()) end)

    assert {:error, :invalid_first_publication_notice} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | data: Map.delete(event.data, "occurred_at")
             })

    assert {:ok, :captured} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(event)

    assert {:ok, :replayed} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(event)

    assert {:ok, :replayed} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | id: Ecto.UUID.generate()
             })

    assert {:error, :snapshot_conflict} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | data: Map.put(event.data, "occurrence_ref", Ecto.UUID.generate())
             })

    assert {:error, :snapshot_conflict} =
             CMS.Articles.Effects.Publish.deliver_first_publish_notification(%{
               event
               | data: Map.put(event.data, "notify_user_ids", [other.id])
             })

    assert {:ok, []} = NotificationStore.page(other.id, 10)
    assert {:ok, [%{activity_at: time}]} = NotificationStore.page(recipient.id, 10)
    assert DateTime.compare(time, public.published_at) == :eq
    assert {:ok, %{notification: 1}} = NotificationRead.summary(recipient.id)
    assert {:ok, %{"author" => author}} = NotificationSnapshot.publication(recipient.id, event.id)
    assert author["id"] == event.data["author"]["id"]
    assert :error == Map.fetch(event.data, "recipient_ids")
    authorize = NotificationAccess.scoped_authorizer(recipient.id)

    assert {:ok, %{notification: 1}} =
             NotificationRead.checked_summary(recipient.id, 10, authorize)

    assert {:ok, [%{id: message}]} = NotificationStore.page(recipient.id, 10)
    assert {:ok, ref} = NotificationRead.reference(recipient.id, message, authorize)
    admin = Repo.get_by!(CommunityAdmin, community_id: community.id, user_id: recipient.id)
    Repo.delete!(admin)
    assert {:error, :unavailable} = NotificationRead.confirm(recipient.id, ref, authorize)

    assert {:ok, %{notification: 0}} =
             NotificationRead.checked_summary(recipient.id, 10, authorize)

    assert {:error, :unavailable} = NotificationSnapshot.publication(recipient.id, event.id)
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.Inbox.summary(recipient)

    assert {:error, %{reason: :inbox_unavailable}} =
             Accounts.Inbox.page(recipient, :notification, %GroupherServer.Pagi.Params.Cursor{
               first: 10
             })
  end

  test "共同作者请求按原始事件认领，重复交接不会再增加未读" do
    {_, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)

    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, :replayed} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, [%{id: message}]} = NotificationStore.page(subject.id, 10)
    assert {:ok, %{id: id}} = NotificationRequest.detail(subject.id, message)
    assert id == request.id
    assert {:ok, %{notification: 1}} = NotificationRead.summary(subject.id)

    assert 1 ==
             Repo.aggregate(
               from(n in "notice_facts",
                 where: n.recipient_id == ^subject.id and n.occurrence_type == "request"
               ),
               :count,
               prefix: "messaging"
             )
  end

  test "真实共同作者请求与关注同时入箱，隔离复核仅承认原请求当前身份" do
    {_, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    article = Repo.get!(Article, post.id)

    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, [%{id: message, notice_id: notice}]} = NotificationStore.page(subject.id, 10)
    assert {:ok, _} = Accounts.follow_user(stranger, subject)
    relation = Repo.get_by!(UserFollower, user_id: subject.id, follower_id: stranger.id)
    follow = Fact.source("user_followed", Jason.encode!([relation.id]))

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn ->
               Delivery.handle(follow, %{item_key: Delivery.target_key(subject.id)})
             end)

    assert {:ok, %{notification: 2}} = NotificationRead.summary(subject.id)
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.Inbox.summary(subject)

    assert {:error, %{reason: :inbox_unavailable}} =
             Accounts.Inbox.page(subject, :notification, %GroupherServer.Pagi.Params.Cursor{
               first: 10
             })

    original = {request.id, article.id, request.revision, :created}
    wrong_article = {request.id, Ecto.UUID.generate(), request.revision, :created}
    wrong_event = {request.id, article.id, request.revision, :cancelled}
    missing = {Ecto.UUID.generate(), article.id, request.revision, :created}
    candidates = [original, wrong_article, wrong_event, missing]
    expected = MapSet.new([original])
    assert {:ok, ^expected} = CoAuthorQuery.visible_request_occurrences(subject, candidates)
    assert {:ok, denied} = CoAuthorQuery.visible_request_occurrences(stranger, candidates)
    assert MapSet.size(denied) == 0

    {:ok, second} =
      CreateRequest.execute(
        article,
        stranger,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    another = {second.id, article.id, second.revision, :created}

    {single, single_sql} =
      SqlCapture.capture("coauthor-one", "coauthor-access", fn ->
        CoAuthorQuery.visible_request_occurrences(owner, [original])
      end)

    {batch, batch_sql} =
      SqlCapture.capture("coauthor-two", "coauthor-access", fn ->
        CoAuthorQuery.visible_request_occurrences(owner, [original, another])
      end)

    assert single == {:ok, expected}
    assert batch == {:ok, MapSet.new([original, another])}
    counts = SqlCapture.counts(batch_sql.queries)
    assert counts["sql-count"] == SqlCapture.counts(single_sql.queries)["sql-count"]
    assert Enum.count(batch_sql.queries, &(&1.source == "article_co_author_requests")) == 1

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      refute Enum.any?(batch_sql.queries, fn query ->
               String.contains?(query.normalizedSql, [
                 "FOR UPDATE",
                 "FOR NO KEY UPDATE",
                 "FOR SHARE"
               ])
             end)
    end

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({counts, batch_sql.elapsedUs, SqlCapture.fingerprints(batch_sql.queries)},
        label: "共同作者请求批量复核 SQL"
      )
    end

    expired_at = DateTime.add(DateTime.utc_now(:second), -1, :second)
    assert {:ok, _} = second |> Ecto.Changeset.change(expires_at: expired_at) |> Repo.update()

    assert {:ok, ^expected} =
             CoAuthorQuery.visible_request_occurrences(owner, [original, another])

    authorize_request = fn
      [] ->
        NotificationAccess.authorize(subject.id, [])

      [^notice] ->
        {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])
        {:ok, allowed} = CoAuthorQuery.visible_request_occurrences(subject, [original])

        {:ok, revision,
         if(MapSet.member?(allowed, original), do: MapSet.new([notice]), else: MapSet.new())}
    end

    assert {:ok, ref} = NotificationRead.reference(subject.id, message, authorize_request)

    assert {:ok, _} =
             CMS.Articles.CoAuthors.cancel_request(
               request.id,
               request.revision,
               owner,
               Ecto.UUID.generate()
             )

    cancelled = {request.id, article.id, request.revision + 1, :cancelled}
    expected = MapSet.new([cancelled])

    assert {:ok, ^expected} =
             CoAuthorQuery.visible_request_occurrences(subject, [original, cancelled])

    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, ref, authorize_request)
  end

  test "申请结束与授权修订同事务，旧回读和标读失效，迟到结果保持新申请" do
    {_, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    {:ok, follower} = db_insert(:user)
    article = Repo.get!(Article, post.id)
    assert {:ok, _} = Accounts.follow_user(subject, owner)
    assert {:ok, _} = Accounts.follow_user(follower, owner)

    for actor <- [subject, follower] do
      relation = Repo.get_by!(UserFollower, user_id: owner.id, follower_id: actor.id)
      source = Fact.source("user_followed", Jason.encode!([relation.id]))

      assert {:ok, {:ok, :completed}} =
               Repo.transaction(fn ->
                 Delivery.handle(source, %{item_key: Delivery.target_key(owner.id)})
               end)
    end

    authorize = &NotificationAccess.authorize(owner.id, &1)
    assert {:ok, revision, _} = authorize.([])
    assert {:ok, [%{id: message}]} = NotificationStore.page(owner.id, 10)
    assert {:ok, ref} = NotificationRead.reference(owner.id, message, authorize)
    scan = &NotificationScan.page(owner.id, "notification", revision, 1, 1, &1, authorize)
    assert {:ok, %{pending: true, continuation: cursor}} = scan.(nil)

    apply_for_article = fn ->
      CreateRequest.execute(
        article,
        subject,
        :apply,
        %{"article.read_draft" => true},
        subject,
        Ecto.UUID.generate()
      )
    end

    assert {:ok, first} = apply_for_article.()
    assert {:ok, ^revision, _} = authorize.([])

    cancel = fn ->
      CMS.Articles.CoAuthors.cancel_request(
        first.id,
        first.revision,
        subject,
        Ecto.UUID.generate()
      )
    end

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = cancel.()
               assert {:ok, advanced, _} = authorize.([])
               assert advanced == revision + 1
               Repo.rollback(:probe_rollback)
             end)

    assert %{status: :pending, revision: 1} = Repo.get!(ArticleCoAuthorRequest, first.id)
    assert {:ok, ^revision, _} = authorize.([])
    assert [_created] = Repo.all(from(event in Event, where: event.resource_id == ^first.id))

    assert Repo.exists?(
             from(scan in "inbox_scans",
               where: scan.recipient_id == ^owner.id and scan.state == "scanning"
             ),
             prefix: "messaging"
           )

    assert {:ok, _} = cancel.()
    assert {:ok, after_cancel, _} = authorize.([])
    assert after_cancel == revision + 1
    assert {:error, :unavailable} = scan.(cursor)
    assert {:error, :unavailable} = NotificationRead.confirm(owner.id, ref, authorize)

    assert {:ok, second} = apply_for_article.()
    assert second.id != first.id

    {decision, sample} =
      SqlCapture.capture("coauthor-reject", "coauthor-lifecycle", fn ->
        CMS.Articles.CoAuthors.decide_request(
          second.id,
          second.revision,
          :reject,
          nil,
          owner,
          Ecto.UUID.generate()
        )
      end)

    assert {:ok, _} = decision
    assert {:ok, after_reject, _} = authorize.([])
    assert after_reject == after_cancel + 1

    assert Enum.count(sample.queries, &(&1.source == "inbox_revisions" and &1.verb == "INSERT")) ==
             1

    assert Enum.count(sample.queries, &(&1.source == "inbox_scans" and &1.verb == "UPDATE")) == 1

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({SqlCapture.counts(sample.queries), sample.elapsedUs}, label: "拒绝申请 SQL")

      sample.queries
      |> Enum.filter(fn query ->
        query.source in ["inbox_revisions", "inbox_scans"] or
          String.contains?(Map.get(query, :normalizedSql, ""), "FOR UPDATE")
      end)
      |> Enum.map(&Map.take(&1, [:source, :normalizedSql]))
      |> IO.inspect(label: "拒绝申请锁与修订 SQL")
    end

    assert {:ok, third} = apply_for_article.()
    assert third.id not in [first.id, second.id]
    created = Repo.get_by!(Event, resource_id: third.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, created)

    delayed =
      Repo.one!(
        from(event in Event,
          where:
            event.resource_id == ^first.id and event.event == "article.co_author_request" and
              fragment("?->>'event_type'", event.data) == "cancelled"
        )
      )

    assert {:ok, :created} = Messaging.notify(:article_co_author_request, delayed)
    assert {:ok, :replayed} = Messaging.notify(:article_co_author_request, delayed)
    assert {:ok, ^after_reject, _} = authorize.([])

    fresh = {third.id, article.id, third.revision, :created}
    stale = {first.id, article.id, first.revision, :created}
    expected = MapSet.new([fresh])
    assert {:ok, ^expected} = CoAuthorQuery.visible_request_occurrences(owner, [stale, fresh])
    assert {:error, %{reason: :inbox_unavailable}} = Accounts.Inbox.summary(owner)
  end

  test "普通 Passport 和凭据授权不影响请求资格，Seed 临时 Root 只在原事务内生效" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)
    request = invite(article, owner, subject)
    occurrence = {request.id, article.id, request.revision, :created}
    expected = MapSet.new([occurrence])
    verify = fn -> CoAuthorQuery.visible_request_occurrences(subject, [occurrence]) end
    assert {:ok, ^expected} = verify.()
    assert {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])

    scope = %GlobalGrant{subject_id: subject.id, current: nil}

    assert {:ok, {:ok, row}} =
             Repo.transaction(fn ->
               Passport.grant_in_transaction(subject, scope, %{
                 "community.application.review" => true
               })
             end)

    assert {:ok, ^expected} = verify.()

    assert {:ok, {:ok, revoked}} =
             Repo.transaction(fn ->
               Passport.revoke_in_transaction(subject, %{scope | current: row}, [
                 "community.application.review"
               ])
             end)

    assert revoked.permissions == %{}
    assert {:ok, ^expected} = verify.()

    assert {:ok, owner_revision, _} = NotificationAccess.authorize(owner.id, [])

    assert {:ok, %{credential: credential}} =
             Accounts.create_credential(
               :api,
               owner,
               "request permission regression",
               [%{community_id: community.id, permissions: %{"analysis.web.read" => true}}],
               DateTime.add(DateTime.utc_now(), 3600),
               Ecto.UUID.generate()
             )

    assert {:ok, ^expected} = verify.()
    assert {:ok, ^expected} = CoAuthorQuery.visible_request_occurrences(owner, [occurrence])

    assert {:ok, %{grants: []}} =
             CMS.revoke_credential_grant(owner, %{id: credential.id, community: community.slug})

    assert {:ok, ^expected} = verify.()
    assert {:ok, ^expected} = CoAuthorQuery.visible_request_occurrences(owner, [occurrence])
    assert {:ok, ^owner_revision, _} = NotificationAccess.authorize(owner.id, [])
    assert {:ok, ^revision, _} = NotificationAccess.authorize(subject.id, [])

    {:ok, outsider} = db_insert(:user)
    denied = MapSet.new()
    assert {:ok, ^denied} = CoAuthorQuery.visible_request_occurrences(outsider, [occurrence])

    assert {:ok, {:ok, ^denied}} =
             Repo.transaction(fn ->
               assert {:ok, ^expected} =
                        Passport.with_seed_root!(outsider.id, fn ->
                          CoAuthorQuery.visible_request_occurrences(outsider, [occurrence])
                        end)

               CoAuthorQuery.visible_request_occurrences(outsider, [occurrence])
             end)

    assert {:ok, ^denied} = CoAuthorQuery.visible_request_occurrences(outsider, [occurrence])
  end

  test "普通文章回收和恢复批量失效真实请求，回滚保留引用，恢复不复活旧引用" do
    {community, post, _, owner} = mock_article(:post)
    article = Repo.get!(Article, post.id)
    {:ok, first} = db_insert(:user)
    {:ok, second} = db_insert(:user)
    request = invite(article, owner, first)
    _other = invite(article, owner, second)
    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, [%{id: message, notice_id: notice}]} = NotificationStore.page(first.id, 10)

    occurrence = {request.id, article.id, request.revision, :created}
    expected = MapSet.new([occurrence])
    verify = fn -> CoAuthorQuery.visible_request_occurrences(first, [occurrence]) end

    authorize = fn [^notice] ->
      {:ok, revision, _} = NotificationAccess.authorize(first.id, [])
      {:ok, allowed} = verify.()

      visible =
        if MapSet.member?(allowed, occurrence), do: MapSet.new([notice]), else: MapSet.new()

      {:ok, revision, visible}
    end

    assert {:ok, old_ref} = NotificationRead.reference(first.id, message, authorize)

    revisions = fn ->
      Enum.map([owner, first, second], fn user ->
        {:ok, revision, _} = NotificationAccess.authorize(user.id, [])
        revision
      end)
    end

    [owner_revision, first_revision, second_revision] = revisions.()
    trash = fn -> CMS.Articles.trash(post, owner, community: community) end

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = trash.()
               assert {:ok, denied} = verify.()
               assert MapSet.size(denied) == 0

               assert {:error, :unavailable} =
                        NotificationRead.confirm(first.id, old_ref, authorize)

               Repo.rollback(:probe_rollback)
             end)

    assert revisions.() == [owner_revision, first_revision, second_revision]
    assert {:ok, 1} = NotificationRead.confirm(first.id, old_ref, authorize)

    {result, trash_sql} = SqlCapture.capture("trash-coauthor", "coauthor-visibility", trash)
    assert {:ok, item} = result
    assert_trash_access_sql(trash_sql)
    assert revisions.() == [owner_revision, first_revision + 1, second_revision + 1]
    assert {:ok, denied} = verify.()
    assert MapSet.size(denied) == 0

    {result, restore_sql} =
      SqlCapture.capture("restore-coauthor", "coauthor-visibility", fn ->
        CMS.Articles.restore_trashed(item.hash_id, owner, community: community)
      end)

    assert {:ok, _} = result
    assert_trash_access_sql(restore_sql)
    assert revisions.() == [owner_revision, first_revision + 2, second_revision + 2]
    assert {:ok, ^expected} = verify.()
    assert {:error, :unavailable} = NotificationRead.confirm(first.id, old_ref, authorize)
    assert {:ok, fresh_ref} = NotificationRead.reference(first.id, message, authorize)
    assert {:ok, 0} = NotificationRead.confirm(first.id, fresh_ref, authorize)

    assert {:error, %{reason: :inbox_unavailable}} =
             Accounts.Inbox.page(first, :notification, %GroupherServer.Pagi.Params.Cursor{
               first: 10
             })
  end

  test "解绑保留另一公开绑定，迁入隐藏绑定再迁回不会恢复旧引用" do
    {source, post, _, owner} = mock_article(:post)
    {:ok, target} = mock_community(owner)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)
    request = invite(article, owner, subject)
    {verify, expected, denied} = request_check(article, subject, request)

    assert {:ok, _} =
             CMS.Articles.mirror(target, article.id, [], owner, source, Ecto.UUID.generate())

    assert {:ok, _} = CMS.Articles.unmirror(target, article.id, owner, Ecto.UUID.generate())
    assert {:ok, ^expected} = verify.()

    assert {:ok, _} =
             CMS.Articles.mirror(target, article.id, [], owner, source, Ecto.UUID.generate())

    assert {:ok, hidden} =
             CMS.Articles.CommunityTrash.hide_with_receipt(
               target.slug,
               :post,
               article.id,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, ^expected} = verify.()
    {reference, authorize} = request_reference(subject, request, verify, expected)
    command = Ecto.UUID.generate()
    move = fn -> CMS.Articles.move(source, target, article.id, [], owner, command) end
    {result, sql} = SqlCapture.capture("move-coauthor", "coauthor-visibility", move)
    assert {:ok, _} = result
    assert_trash_access_sql(sql, 1)
    assert {:ok, ^denied} = verify.()
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, reference, authorize)

    assert {:ok, _} =
             CMS.Articles.CommunityTrash.restore_with_receipt(
               target.slug,
               :post,
               article.id,
               hidden.id,
               hidden.record_revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Articles.move(target, source, article.id, [], owner, Ecto.UUID.generate())

    assert {:ok, ^expected} = verify.()
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, reference, authorize)
    assert {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])
    assert {:ok, _} = move.()
    assert {:ok, ^revision, _} = NotificationAccess.authorize(subject.id, [])
    assert {:ok, ^expected} = verify.()
  end

  test "社区失去公开资格会改变作用域版本，订阅退出不影响原请求 Gate" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)
    request = invite(article, owner, subject)
    {verify, expected, denied} = request_check(article, subject, request)
    capture = fn -> CoAuthorQuery.request_community_versions([article.id]) end
    assert {:ok, _} = CMS.Communities.subscribe(community, subject, Ecto.UUID.generate())
    assert {:ok, ^expected} = verify.()

    {{:ok, old_scope}, sql} =
      SqlCapture.capture("community-coauthor-scope", "coauthor-visibility", capture)

    assert [%{verb: "SELECT", source: "article_bindings"}] = sql.queries
    assert MapSet.size(old_scope) == 1
    assert {:ok, _} = CMS.Communities.unsubscribe(community, subject, Ecto.UUID.generate())
    assert {:ok, ^expected} = verify.()
    assert {:ok, ^old_scope} = capture.()

    verify_with_scope = fn ->
      with {:ok, ^old_scope} <- capture.() do
        verify.()
      else
        _ -> {:ok, denied}
      end
    end

    {reference, authorize} = request_reference(subject, request, verify_with_scope, expected)
    lifecycle = CMS.Communities.Lifecycle
    assert {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])

    assert {:ok, _} =
             lifecycle.apply_blocker(
               community.slug,
               %{blocker_type: :moderation_suspend, cause_code: "inbox_visibility"},
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, ^denied} = verify.()
    assert {:ok, restricted} = capture.()
    refute restricted == old_scope
    assert {:ok, ^revision, _} = NotificationAccess.authorize(subject.id, [])

    assert {:ok, _} =
             lifecycle.release_blocker(
               community.slug,
               :moderation_suspend,
               nil,
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, ^expected} = verify.()
    assert {:ok, restored} = capture.()
    refute restored in [old_scope, restricted]
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, reference, authorize)
  end

  test "移除有审核读取权的社区成员撤销受限请求，重授不恢复旧引用" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)
    request = invite(article, owner, subject)
    {verify, expected, denied} = request_check(article, subject, request)

    grant = fn ->
      %CommunityAdmin{}
      |> CommunityAdmin.changeset(%{
        user_id: subject.id,
        community_id: community.id,
        permissions: %{"review.read" => true}
      })
      |> Repo.insert!()
    end

    member = grant.()

    Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: article.id,
      community_id: community.id,
      type: :ai_suspect_hold,
      source_ref: "inbox-review-#{article.id}",
      source: :request,
      applied_at: DateTime.utc_now(:second)
    })

    assert {:ok, ^expected} = verify.()
    {reference, authorize} = request_reference(subject, request, verify, expected)
    assert {:ok, owner_revision, _} = NotificationAccess.authorize(owner.id, [])

    {result, sql} =
      SqlCapture.capture("remove-coauthor-reviewer", "coauthor-visibility", fn ->
        CMS.Communities.Admins.remove(
          community.ref,
          member.id,
          member.revision,
          owner,
          Ecto.UUID.generate()
        )
      end)

    assert {:ok, _} = result
    assert_trash_access_sql(sql, 1)
    assert {:ok, ^denied} = verify.()
    assert {:ok, ^owner_revision, _} = NotificationAccess.authorize(owner.id, [])
    _restored = grant.()
    assert {:ok, ^expected} = verify.()
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, reference, authorize)
  end

  test "真实审核限制和 Passport 撤权恢复后旧引用失效" do
    {community, post, _, owner} = mock_article(:post)
    article = Repo.get!(Article, post.id)
    {:ok, subject} = db_insert(:user)
    {:ok, unrelated} = db_insert(:user)
    deliver_request(invite(article, owner, subject))

    assert {:ok, _} =
             CreateRequest.execute(
               article,
               unrelated,
               :apply,
               %{"article.read_draft" => true},
               unrelated,
               Ecto.UUID.generate()
             )

    assert {:ok, _} = Accounts.follow_user(unrelated, subject)
    relation = Repo.get_by!(UserFollower, user_id: subject.id, follower_id: unrelated.id)
    follow = Fact.source("user_followed", Jason.encode!([relation.id]))

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn ->
               Delivery.handle(follow, %{item_key: Delivery.target_key(subject.id)})
             end)

    notice = request_notice_id(subject, community, post)
    assert {:ok, messages} = NotificationStore.page(subject.id, 10)
    request_message = Enum.find(messages, &(&1.notice_id == notice)).id

    member =
      %CommunityAdmin{}
      |> CommunityAdmin.changeset(%{
        user_id: subject.id,
        community_id: community.id,
        permissions: %{}
      })
      |> Repo.insert!()

    authorize = NotificationAccess.scoped_authorizer(subject.id)

    reference = fn ->
      assert {:ok, reference} = NotificationRead.reference(subject.id, request_message, authorize)
      reference
    end

    initial = reference.()
    scope = "community:#{community.id}"

    hold = &apply_inbox_review_hold(article, &1)

    release = fn scope, block ->
      Repo.transact_result(fn ->
        with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article) do
          CMS.Articles.Lifecycle.end_review_blocks(
            lifecycle,
            scope,
            [block.id],
            Ecto.UUID.generate(),
            "review_approved"
          )
        end
      end)
    end

    edit = fn permissions ->
      current = Repo.get!(CommunityAdmin, member.id)

      CMS.update_community_admin_permissions(
        community.ref,
        member.id,
        current.revision,
        permissions,
        owner,
        Ecto.UUID.generate()
      )
    end

    assert {:ok, unrelated_revision, _} = NotificationAccess.authorize(unrelated.id, [])
    assert {:ok, initial_revision, _} = NotificationAccess.authorize(subject.id, [])

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = hold.(scope)

               assert {:error, :unavailable} =
                        NotificationRead.confirm(subject.id, initial, authorize)

               Repo.rollback(:probe_rollback)
             end)

    assert {:ok, ^initial_revision, _} = NotificationAccess.authorize(subject.id, [])

    {result, sql} =
      SqlCapture.capture("review-hold", "coauthor-visibility", fn -> hold.(scope) end)

    assert {:ok, block} = result
    assert_trash_access_sql(sql, 1)
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, initial, authorize)
    assert {:ok, %{entries: [%{id: follow_id}]}} = scoped_scan(subject, nil, 10, 500)
    refute follow_id == request_message

    {result, sql} =
      SqlCapture.capture("review-release", "coauthor-visibility", fn -> release.(scope, block) end)

    assert {:ok, :pass} = result
    assert_trash_access_sql(sql, 1)
    after_hold = NotificationRead.confirm(subject.id, initial, authorize)

    assert {:ok, block} = hold.(scope)
    assert {:ok, _} = edit.(%{"review.read" => true})
    local = reference.()
    assert {:ok, local_revision, _} = NotificationAccess.authorize(subject.id, [])

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = edit.(%{})
               Repo.rollback(:probe_rollback)
             end)

    assert {:ok, ^local_revision, _} = NotificationAccess.authorize(subject.id, [])

    {result, sql} =
      SqlCapture.capture("review-community-edit", "coauthor-visibility", fn -> edit.(%{}) end)

    assert {:ok, _} = result
    assert_trash_access_sql(sql, 1)
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, local, authorize)
    assert {:ok, _} = edit.(%{"review.read" => true})
    after_local = NotificationRead.confirm(subject.id, local, authorize)
    assert {:ok, :pass} = release.(scope, block)

    assert {:ok, _} = hold.("platform")
    global = %GlobalGrant{subject_id: subject.id, current: nil}

    grant = fn scope ->
      Repo.transact_result(fn ->
        Passport.grant_in_transaction(subject, scope, %{"review.platform.read" => true})
      end)
    end

    assert {:ok, row} = grant.(global)
    platform = reference.()

    {result, sql} =
      SqlCapture.capture("review-global-edit", "coauthor-visibility", fn ->
        Repo.transact_result(fn ->
          Passport.revoke_in_transaction(subject, %{global | current: row}, [
            "review.platform.read"
          ])
        end)
      end)

    assert {:ok, revoked} = result
    assert_trash_access_sql(sql, 1)

    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, platform, authorize)
    assert {:ok, _} = grant.(%{global | current: revoked})
    after_global = NotificationRead.confirm(subject.id, platform, authorize)

    assert {:ok, ^unrelated_revision, _} = NotificationAccess.authorize(unrelated.id, [])

    assert {after_hold, after_local, after_global} ==
             {{:error, :unavailable}, {:error, :unavailable}, {:error, :unavailable}}

    assert {:ok, restored_revision, _} = NotificationAccess.authorize(subject.id, [])
    assert {:ok, masked_block} = hold.(scope)
    assert {:ok, _} = edit.(%{})
    assert {:ok, :pass} = release.(scope, masked_block)
    assert {:ok, ^restored_revision, _} = NotificationAccess.authorize(subject.id, [])
    assert {:ok, %{entries: [_, _]}} = scoped_scan(subject, nil, 10, 500)

    assert {:ok, 2} =
             NotificationRead.all(subject.id, "notification", Ecto.UUID.generate(), authorize)
  end

  test "并发审核撤权提交前标读等待收件人锁，提交后拒绝原引用" do
    {community, article, subject, reference} =
      Sandbox.unboxed_run(Repo, fn ->
        {community, post, _, owner} = mock_article(:post)
        article = Repo.get!(Article, post.id)
        {:ok, subject} = db_insert(:user)
        deliver_request(invite(article, owner, subject))
        assert {:ok, %{entries: [%{read_ref: reference}]}} = scoped_scan(subject, nil, 10, 500)
        {community, article, subject, reference}
      end)

    parent = self()

    writer =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            assert {:ok, _} = apply_inbox_review_hold(article, "community:#{community.id}")
            send(parent, :review_changed)

            receive do
              :commit_review -> {:ok, :committed}
            after
              5000 -> Repo.rollback(:review_timeout)
            end
          end)
        end)
      end)

    assert_receive :review_changed, 5000

    reader =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          send(parent, :confirm_started)

          NotificationRead.confirm(
            subject.id,
            reference,
            NotificationAccess.scoped_authorizer(subject.id)
          )
        end)
      end)

    assert_receive :confirm_started, 5000

    try do
      assert Task.yield(reader, 100) == nil
    after
      send(writer.pid, :commit_review)
    end

    assert {:ok, :committed} = Task.await(writer)
    assert {:error, :unavailable} = Task.await(reader)
  end

  defp apply_inbox_review_hold(article, scope) do
    Repo.transact_result(fn ->
      with {:ok, lifecycle} <- CMS.Articles.Lifecycle.lock(article) do
        CMS.Articles.Lifecycle.apply_review_block(lifecycle, %{
          operation_ref: Ecto.UUID.generate(),
          scope_key: scope,
          type: :manual_hold,
          source_ref: Ecto.UUID.generate(),
          source: :human,
          applied_at: DateTime.utc_now(:second)
        })
      end
    end)
  end

  test "作用域扫描跨页；社区恢复拒绝旧游标和请求引用，其他社区与关注仍有效" do
    {first_community, post, _, owner} = mock_article(:post)
    {other_community, other_post, _, other_owner} = mock_article(:post)
    {:ok, unrelated} = mock_community(owner)
    {:ok, alternate} = mock_community(owner)
    {:ok, subject} = db_insert(:user)

    assert {:ok, _} =
             CMS.Articles.mirror(
               alternate,
               post.id,
               [],
               owner,
               first_community,
               Ecto.UUID.generate()
             )

    deliver_request(invite(Repo.get!(Article, post.id), owner, subject))
    deliver_request(invite(Repo.get!(Article, other_post.id), other_owner, subject))
    assert {:ok, _} = Accounts.follow_user(owner, subject)
    relation = Repo.get_by!(UserFollower, user_id: subject.id, follower_id: owner.id)
    follow = Fact.source("user_followed", Jason.encode!([relation.id]))

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn ->
               Delivery.handle(follow, %{item_key: Delivery.target_key(subject.id)})
             end)

    authorize = NotificationAccess.scoped_authorizer(subject.id)
    scan = &scoped_scan(subject, &1, 1, 500)

    {result, sql} =
      SqlCapture.capture("community-proof-page", "scoped-inbox", fn -> scan.(nil) end)

    assert {:ok, %{continuation: cursor, entries: [first]}} = result
    assert is_binary(cursor)

    version_queries = Enum.filter(sql.queries, &(&1.source == "community_lifecycles"))
    assert length(version_queries) in 1..4

    if System.get_env("SCENARIO_SQL_ATTRIBUTION") == "1" do
      version_locks =
        Enum.filter(version_queries, &String.contains?(&1.normalizedSql, "FOR SHARE SKIP LOCKED"))

      assert version_locks != []

      assert Enum.all?(version_locks, fn query ->
               String.contains?(query.normalizedSql, ~s("community_id" = ANY)) and
                 String.contains?(query.normalizedSql, ~s(ORDER BY c0."community_id"))
             end)
    end

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect(
        {SqlCapture.counts(sql.queries), sql.elapsedUs, SqlCapture.fingerprints(version_queries)},
        label: "作用域扫描版本锁 SQL"
      )
    end

    restrict_community(unrelated)
    assert {:ok, %{continuation: next, entries: [second]}} = scan.(cursor)
    assert {:ok, %{continuation: nil, entries: [third]}} = scan.(next)
    assert {:ok, projected} = NotificationStore.page(subject.id, 10)

    references =
      Map.new([first, second, third], fn entry ->
        row = Enum.find(projected, &(&1.id == entry.id))
        {row.notice_id || :follow, entry.read_ref}
      end)

    first_notice = request_notice_id(subject, first_community, post)
    other_notice = request_notice_id(subject, other_community, other_post)
    restrict_community(first_community)
    assert {:error, :unavailable} = scan.(cursor)
    restore_community(first_community)
    assert {:error, :unavailable} = scan.(cursor)

    assert {:error, :unavailable} =
             NotificationRead.confirm(subject.id, references[first_notice], authorize)

    assert {:ok, 1} = NotificationRead.confirm(subject.id, references[other_notice], authorize)
    assert {:ok, 1} = NotificationRead.confirm(subject.id, references.follow, authorize)
  end

  test "500 条确认提交后社区暂停并恢复，原操作只重放部分终态" do
    {community, post, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    article = Repo.get!(Article, post.id)

    fixture =
      for id <- 1..500 do
        %{
          recipient_id: subject.id,
          actor_id: owner.id,
          occurred_at: DateTime.utc_now(),
          scope: {:shared, 0},
          proof: :confirmed,
          source: {:upvote, to_string(id), :article, Ecto.UUID.generate()}
        }
      end

    assert {:ok, created} = NotificationStore.create_batch(fixture)
    assert length(created) == 500
    deliver_request(invite(article, owner, subject))
    request_id = request_notice_id(subject, community, post)
    real_authority = NotificationAccess.scoped_authorizer(subject.id)

    # 500 条独立展示只用于触发真实批次；待续的共同作者请求走真实 CMS Gate。
    authority = fn
      :facts, ids ->
        {real, fixture_ids} = Enum.split_with(ids, &(&1 == request_id))

        with {:ok, revision, visible, versions} <- real_authority.(:facts, real) do
          {:ok, revision, MapSet.union(visible, MapSet.new(fixture_ids)),
           Map.merge(versions, Map.new(fixture_ids, &{&1, %{}}))}
        end

      :versions, versions ->
        real_authority.(:versions, versions)
    end

    {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])
    page = &NotificationScan.page(subject.id, "notification", revision, 1, 500, &1, authority)
    assert {:ok, %{pending: true, continuation: cursor}} = page.(nil)
    assert {:ok, %{pending: false}} = page.(cursor)
    operation = Ecto.UUID.generate()
    confirm = fn -> NotificationRead.all(subject.id, "notification", operation, authority) end
    assert {:ok, %{state: :pending, affected_count: 500}} = confirm.()
    restrict_community(community)
    restore_community(community)
    terminal = {:ok, %{state: :partial, affected_count: 500}}
    assert confirm.() == terminal
    assert confirm.() == terminal
    assert {:ok, %{notification: 1}} = NotificationRead.summary(subject.id)
  end

  test "独立连接持有社区写锁时标读不等待；恢复后拒绝原引用" do
    {community, subject, reference} =
      Sandbox.unboxed_run(Repo, fn ->
        {community, post, _, owner} = mock_article(:post)
        {:ok, subject} = db_insert(:user)
        deliver_request(invite(Repo.get!(Article, post.id), owner, subject))
        assert {:ok, %{entries: [%{read_ref: reference}]}} = scoped_scan(subject, nil, 1, 500)
        {community, subject, reference}
      end)

    parent = self()

    writer =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            Repo.one!(
              from(row in CMS.Model.CommunityLifecycle,
                where: row.community_id == ^community.id,
                lock: "FOR UPDATE"
              )
            )

            send(parent, :community_locked)

            receive do
              :release_community -> restrict_community(community)
            after
              10_000 -> Repo.rollback(:reader_did_not_finish)
            end
          end)
        end)
      end)

    confirm = fn ->
      Sandbox.unboxed_run(Repo, fn ->
        NotificationRead.confirm(
          subject.id,
          reference,
          NotificationAccess.scoped_authorizer(subject.id)
        )
      end)
    end

    assert_receive :community_locked, 5_000

    try do
      reader = Task.async(confirm)
      assert {:ok, {:error, :unavailable}} = Task.yield(reader, 5_000)
    after
      send(writer.pid, :release_community)
    end

    assert {:ok, _} = Task.await(writer, 10_000)
    assert {:error, :unavailable} = confirm.()
    Sandbox.unboxed_run(Repo, fn -> restore_community(community) end)
    assert {:error, :unavailable} = confirm.()
  end

  test "Doc 工作区回收及永久清除撤销请求；回滚保留原授权" do
    {community, doc, _, owner} = mock_article(:doc)
    article = Repo.get!(Article, doc.id)
    {:ok, subject} = db_insert(:user)
    deliver_request(invite(article, owner, subject))
    node = Repo.get_by!(DocsTreeNode, community_id: community.id, stage: :draft, doc_id: doc.id)
    authorize = NotificationAccess.scoped_authorizer(subject.id)
    assert {:ok, %{entries: [%{read_ref: reference}]}} = scoped_scan(subject, nil, 10, 500)
    assert is_binary(reference)

    delete = fn ->
      {:ok, queue} = Queue.read(community)

      DeleteWorkspaceNode.execute(
        community,
        queue.tree_lock_version,
        queue.queue_revision,
        node.node_id,
        nil,
        owner,
        Ecto.UUID.generate()
      )
    end

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = delete.()

               assert {:error, :unavailable} =
                        NotificationRead.confirm(subject.id, reference, authorize)

               Repo.rollback(:probe_rollback)
             end)

    assert {:ok, 1} = NotificationRead.confirm(subject.id, reference, authorize)
    {:ok, other} = db_insert(:user)
    late = invite(article, owner, other)
    {result, sql} = SqlCapture.capture("doc-trash", "coauthor-visibility", delete)
    assert {:ok, deleted} = result
    assert_trash_access_sql(sql, 2)
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, reference, authorize)

    {:ok, queue} = Queue.read(community)

    assert {:ok, _} =
             ReleaseQueue.execute(community, queue.queue_revision, owner, Ecto.UUID.generate())

    purge = fn ->
      {:ok, queue} = Queue.read(community)

      PurgeWorkspaceTrash.execute(
        community,
        queue.queue_revision,
        deleted.trash_action_id,
        owner,
        Ecto.UUID.generate()
      )
    end

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = purge.()
               Repo.rollback(:probe_rollback)
             end)

    assert {:ok, :shared} = CMS.article_co_author_request_scope(late.id, article.id)
    {result, sql} = SqlCapture.capture("doc-purge", "coauthor-visibility", purge)
    assert {:ok, _} = result
    assert_trash_access_sql(sql, 2)
    assert Repo.get(Article, article.id)
    assert_late_request_rejected(late)
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, reference, authorize)
    assert {:ok, %{entries: []}} = scoped_scan(subject, nil, 10, 500)
  end

  test "普通文章永久删除后，混合扫描保留关注，迟到请求不能入箱" do
    {community, post, _, owner} = mock_article(:post)
    article = Repo.get!(Article, post.id)
    {:ok, subject} = db_insert(:user)
    request = invite(article, owner, subject)
    deliver_request(request)
    {:ok, other} = db_insert(:user)
    late = invite(article, owner, other)
    assert {:ok, _} = Accounts.follow_user(owner, subject)
    relation = Repo.get_by!(UserFollower, user_id: subject.id, follower_id: owner.id)
    follow = Fact.source("user_followed", Jason.encode!([relation.id]))

    assert {:ok, {:ok, :completed}} =
             Repo.transaction(fn ->
               Delivery.handle(follow, %{item_key: Delivery.target_key(subject.id)})
             end)

    assert {:ok, %{entries: before}} = scoped_scan(subject, nil, 10, 500)
    assert length(before) == 2
    assert {:ok, records} = NotificationStore.page(subject.id, 10)
    request_id = request_notice_id(subject, community, post)
    %{id: request_message} = Enum.find(records, &(&1.notice_id == request_id))
    old = Enum.find(before, &(&1.id == request_message)).read_ref
    authorize = NotificationAccess.scoped_authorizer(subject.id)
    operation = Ecto.UUID.generate()
    assert {:ok, 2} = NotificationRead.all(subject.id, "notification", operation, authorize)
    assert {:ok, item} = CMS.Articles.trash(post, owner, community: community)

    purge = fn ->
      CMS.Articles.permanently_delete_trashed(item.hash_id, owner, community: community)
    end

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = purge.()
               refute Repo.get(Article, article.id)
               Repo.rollback(:probe_rollback)
             end)

    assert Repo.get(ArticleCoAuthorRequest, late.id)
    {result, sql} = SqlCapture.capture("article-purge", "coauthor-visibility", purge)
    assert {:ok, %{done: true}} = result
    assert_trash_access_sql(sql, 2)
    refute Repo.get(Article, article.id)
    assert_late_request_rejected(late)
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, old, authorize)
    assert {:ok, 2} = NotificationRead.all(subject.id, "notification", operation, authorize)

    assert {:ok, %{entries: [%{id: id, read_ref: reference}]}} =
             scoped_scan(subject, nil, 10, 500)

    refute id == request_message
    assert {:ok, 0} = NotificationRead.confirm(subject.id, reference, authorize)

    assert {:ok, [:created]} =
             NotificationStore.create_batch([
               %{
                 recipient_id: subject.id,
                 actor_id: owner.id,
                 occurred_at: DateTime.utc_now(),
                 scope: {:shared, 0},
                 proof: :confirmed,
                 source: {:upvote, "1", :article, Ecto.UUID.generate()}
               }
             ])

    assert {:error, :unavailable} = scoped_scan(subject, nil, 10, 500)

    assert {:error, :unavailable} =
             NotificationRead.all(subject.id, "notification", Ecto.UUID.generate(), authorize)
  end

  defp assert_late_request_rejected(request) do
    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:error, :invalid_snapshot} = Messaging.notify(:article_co_author_request, event)
  end

  defp scoped_scan(subject, cursor, size, batch) do
    {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])

    NotificationScan.page(
      subject.id,
      "notification",
      revision,
      size,
      batch,
      cursor,
      NotificationAccess.scoped_authorizer(subject.id)
    )
  end

  defp deliver_request(request) do
    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
  end

  defp request_notice_id(subject, _community, post) do
    request =
      Repo.get_by!(ArticleCoAuthorRequest, article_id: post.id, subject_user_id: subject.id)

    occurrence = "article_co_author:#{request.id}:#{request.revision}:created"

    Repo.one!(
      from(n in "notice_facts",
        where: n.recipient_id == ^subject.id and n.occurrence_ref == ^occurrence,
        select: n.id
      ),
      prefix: "messaging"
    )
  end

  defp restrict_community(community) do
    assert {:ok, _} =
             CMS.Communities.Lifecycle.apply_blocker(
               community.slug,
               %{blocker_type: :moderation_suspend, cause_code: "scoped_inbox"},
               operation_ref: Ecto.UUID.generate()
             )
  end

  defp restore_community(community) do
    assert {:ok, _} =
             CMS.Communities.Lifecycle.release_blocker(
               community.slug,
               :moderation_suspend,
               nil,
               operation_ref: Ecto.UUID.generate()
             )
  end

  defp request_check(article, subject, request) do
    occurrence = {request.id, article.id, request.revision, :created}
    verify = fn -> CoAuthorQuery.visible_request_occurrences(subject, [occurrence]) end
    {verify, MapSet.new([occurrence]), MapSet.new()}
  end

  defp request_reference(subject, request, verify, expected) do
    event = Repo.get_by!(Event, resource_id: request.id, event: "article.co_author_request")
    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, [%{id: message, notice_id: notice}]} = NotificationStore.page(subject.id, 10)

    authorize = fn [^notice] ->
      {:ok, revision, _} = NotificationAccess.authorize(subject.id, [])
      {:ok, visible} = verify.()
      {:ok, revision, if(visible == expected, do: MapSet.new([notice]), else: MapSet.new())}
    end

    assert {:ok, reference} = NotificationRead.reference(subject.id, message, authorize)
    {reference, authorize}
  end

  defp invite(article, owner, subject) do
    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        %{"article.read_draft" => true},
        owner,
        Ecto.UUID.generate()
      )

    request
  end

  defp assert_trash_access_sql(sql, recipients \\ 2) do
    assert [%{verb: "INSERT", rows: ^recipients}] =
             Enum.filter(sql.queries, &(&1.source == "inbox_revisions"))

    assert [%{verb: "UPDATE"}] = Enum.filter(sql.queries, &(&1.source == "inbox_scans"))

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({sql.requestId, SqlCapture.counts(sql.queries), sql.elapsedUs})

      sql.queries
      |> Enum.filter(fn query ->
        query.source in ["inbox_revisions", "inbox_scans"] or
          String.contains?(Map.get(query, :normalizedSql, ""), ["FOR UPDATE", "FOR NO KEY UPDATE"])
      end)
      |> Enum.map(&Map.take(&1, [:source, :normalizedSql]))
      |> IO.inspect(label: "文章回收或恢复锁与修订 SQL")
    end
  end
end
