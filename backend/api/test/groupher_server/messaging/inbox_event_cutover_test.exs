defmodule GroupherServer.Test.Messaging.InboxEventCutoverTest do
  @moduledoc "真实 CMS 命令的首次发布和请求交接，核对唯一事实和重放。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{Accounts, CMS, Messaging}
  alias Accounts.Fans.{Delivery, Fact}
  alias Accounts.Model.UserFollower
  alias CMS.Articles.CoAuthors.Commands.CreateRequest
  alias CMS.Articles.CoAuthors.Query, as: CoAuthorQuery

  alias CMS.Model.{
    Article,
    ArticleCoAuthorRequest,
    ArticlePublic,
    ArticleSnapshot,
    CommunityAdmin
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
end
