defmodule GroupherServer.Test.CMS.Articles.CoAuthors.MemberCommandsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, Messaging, Repo}
  alias GroupherServer.Performance.SqlCapture

  alias CMS.Articles.CoAuthors.Commands.{
    CancelRequest,
    CreateRequest,
    DecideRequest,
    LeaveMember,
    RemoveMember,
    UpdatePermissions
  }

  alias CMS.Articles.CoAuthors.Query
  alias CMS.Outbox.Event
  alias Messaging.{NotificationAccess, NotificationRead, NotificationStore}

  alias CMS.Model.{
    Article,
    ArticleCoAuthor,
    ArticleCoAuthorEvent,
    ArticleCoAuthorRequest,
    ArticleWorkingCopy
  }

  @base_permissions %{"article.read_draft" => true, "article.update" => true}
  @application_permissions %{
    "article.read_draft" => true,
    "article.update" => true,
    "article.publish" => true
  }

  test "application acceptance can grant a validated subset and returns the member" do
    {_community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    {:ok, subject} = db_insert(:user)

    assert {:ok, request} =
             CreateRequest.execute(
               article,
               subject,
               :apply,
               @application_permissions,
               subject,
               Ecto.UUID.generate()
             )

    approved = %{"article.read_draft" => true}

    assert {:ok, {decided, %ArticleCoAuthor{} = member}} =
             DecideRequest.execute(
               article,
               request.id,
               request.revision,
               :accept,
               approved,
               owner,
               Ecto.UUID.generate()
             )

    assert decided.decision == :accept
    assert member.permissions == approved
    assert Enum.any?(article_events(article.id, subject.id), &(&1.type == :join))
  end

  test "cancel and reject enforce the request revision" do
    {_community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    {:ok, subject} = db_insert(:user)

    assert {:ok, cancelled_request} =
             CreateRequest.execute(
               article,
               subject,
               :invite,
               @base_permissions,
               owner,
               Ecto.UUID.generate()
             )

    assert {:error, :request_revision_conflict} =
             CancelRequest.execute(
               article,
               cancelled_request.id,
               cancelled_request.revision + 1,
               subject,
               Ecto.UUID.generate()
             )

    assert {:ok, %ArticleCoAuthorRequest{status: :cancelled}} =
             CancelRequest.execute(
               article,
               cancelled_request.id,
               cancelled_request.revision,
               subject,
               Ecto.UUID.generate()
             )

    assert {:ok, rejected_request} =
             CreateRequest.execute(
               article,
               subject,
               :invite,
               @base_permissions,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, {%ArticleCoAuthorRequest{decision: :reject}, nil}} =
             DecideRequest.execute(
               article,
               rejected_request.id,
               rejected_request.revision,
               :reject,
               nil,
               subject,
               Ecto.UUID.generate()
             )
  end

  test "permission replacement uses Passport revision and records revoke event" do
    {_community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    {:ok, subject} = db_insert(:user)
    member = accept_invite(article, owner, subject)
    before = access_revision(subject)
    owner_before = access_revision(owner)

    {result, sql} =
      SqlCapture.capture("member-update", "coauthor-member-access", fn ->
        UpdatePermissions.execute(
          article,
          member.id,
          member.revision,
          %{"article.read_draft" => true},
          owner,
          Ecto.UUID.generate()
        )
      end)

    assert {:ok, %ArticleCoAuthor{} = updated} = result
    assert_access_sql(sql, 1)
    assert access_revision(subject) == before + 1
    assert access_revision(owner) == owner_before

    assert updated.revision == member.revision + 1
    assert updated.permissions == %{"article.read_draft" => true}
    assert Enum.any?(article_events(article.id, subject.id), &(&1.type == :revoke))

    assert {:ok, ^updated} =
             UpdatePermissions.execute(
               article,
               updated.id,
               updated.revision,
               updated.permissions,
               owner,
               Ecto.UUID.generate()
             )

    assert access_revision(subject) == before + 1
  end

  test "removal cancels a pending application and records both transitions" do
    {_community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    {:ok, subject} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)
    member = accept_invite(article, owner, subject)

    assert {:ok, pending} =
             CreateRequest.execute(
               article,
               subject,
               :apply,
               @application_permissions,
               subject,
               Ecto.UUID.generate()
             )

    before = Enum.map([owner, subject, stranger], &access_revision/1)
    [owner_revision, subject_revision, stranger_revision] = before

    remove = fn ->
      RemoveMember.execute(article, member.id, member.revision, owner, Ecto.UUID.generate())
    end

    assert {:error, :probe_rollback} =
             Repo.transaction(fn ->
               assert {:ok, _} = remove.()
               assert access_revision(owner) == owner_revision + 1
               assert access_revision(subject) == subject_revision + 1
               Repo.rollback(:probe_rollback)
             end)

    assert Repo.get!(ArticleCoAuthor, member.id)
    assert Repo.get!(ArticleCoAuthorRequest, pending.id).status == :pending
    assert Enum.map([owner, subject, stranger], &access_revision/1) == before

    {result, sql} = SqlCapture.capture("member-remove", "coauthor-member-access", remove)
    assert {:ok, %ArticleCoAuthor{} = removed} = result
    assert_access_sql(sql, 2)
    assert access_revision(owner) == owner_revision + 1
    assert access_revision(subject) == subject_revision + 1
    assert access_revision(stranger) == stranger_revision

    refute Repo.get(ArticleCoAuthor, removed.id)
    assert Repo.get!(ArticleCoAuthorRequest, pending.id).status == :cancelled
    assert Enum.any?(article_events(article.id, subject.id), &(&1.type == :remove))
    assert Enum.any?(article_events(article.id, subject.id), &(&1.type == :request_cancel))
  end

  test "member exit preserves the public request subject's eligibility but invalidates old read references" do
    {_community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    {:ok, subject} = db_insert(:user)

    assert {:ok, pending} =
             CreateRequest.execute(
               article,
               subject,
               :apply,
               @base_permissions,
               subject,
               Ecto.UUID.generate()
             )

    assert {:ok, {request, member}} =
             DecideRequest.execute(
               article,
               pending.id,
               pending.revision,
               :accept,
               @base_permissions,
               owner,
               Ecto.UUID.generate()
             )

    event =
      Repo.get_by!(Event,
        resource_id: request.id,
        dedupe_key:
          CMS.Outbox.DedupeKey.encode([
            request.id,
            request.revision,
            :decided,
            subject.id
          ])
      )

    assert {:ok, :created} = Messaging.notify(:article_co_author_request, event)
    assert {:ok, [%{id: message, notice_id: notice}]} = NotificationStore.page(subject.id, 10)
    occurrence = {request.id, article.id, request.revision, :decided}
    expected = MapSet.new([occurrence])

    authorize = fn [^notice] ->
      {:ok, allowed} = Query.visible_request_occurrences(subject, [occurrence])
      assert allowed == expected
      {:ok, access_revision(subject), MapSet.new([notice])}
    end

    assert {:ok, old_reference} = NotificationRead.reference(subject.id, message, authorize)
    before = access_revision(subject)
    owner_before = access_revision(owner)

    {result, sql} =
      SqlCapture.capture("member-exit", "coauthor-member-access", fn ->
        LeaveMember.execute(article, member.revision, subject, Ecto.UUID.generate())
      end)

    assert {:ok, %ArticleCoAuthor{} = exited} = result
    assert_access_sql(sql, 1)

    refute Repo.get(ArticleCoAuthor, exited.id)
    assert Enum.any?(article_events(article.id, subject.id), &(&1.type == :exit))
    assert access_revision(subject) == before + 1
    assert access_revision(owner) == owner_before
    assert {:ok, ^expected} = Query.visible_request_occurrences(subject, [occurrence])
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, old_reference, authorize)

    _restored = accept_invite(article, owner, subject)
    assert {:error, :unavailable} = NotificationRead.confirm(subject.id, old_reference, authorize)
    assert {:ok, fresh_reference} = NotificationRead.reference(subject.id, message, authorize)
    assert {:ok, 1} = NotificationRead.confirm(subject.id, fresh_reference, authorize)
  end

  test "an accepted co-author can save a WorkingCopy and loses access after removal" do
    {community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    working_copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    {:ok, subject} = db_insert(:user)
    member = accept_invite(article, owner, subject)

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               working_copy.id,
               %{title: "co-author edited title"},
               working_copy.revision,
               subject,
               Ecto.UUID.generate()
             )

    assert saved.title == "co-author edited title"
    assert saved.revision == working_copy.revision + 1

    assert {:ok, _removed} =
             RemoveMember.execute(
               article,
               member.id,
               member.revision,
               owner,
               Ecto.UUID.generate()
             )

    assert {:error, _reason} =
             CMS.Articles.save_working_copy(
               article,
               community,
               working_copy.id,
               %{title: "unauthorized overwrite"},
               saved.revision,
               subject,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticleWorkingCopy, working_copy.id).title == "co-author edited title"
  end

  test "member events require a member identity while request events allow none" do
    {:ok, actor} = db_insert(:user)
    {_community, public, _article, _owner} = mock_article(:post)
    now = DateTime.utc_now(:second)

    attrs = %{
      article_id: public.id,
      subject_user_id: actor.id,
      actor_type: :user,
      actor_id: actor.id,
      type: :join,
      before_permissions: %{},
      after_permissions: %{},
      operation_ref: Ecto.UUID.generate(),
      operation_index: 0,
      occurred_at: now
    }

    invalid = ArticleCoAuthorEvent.changeset(%ArticleCoAuthorEvent{}, attrs)
    assert Keyword.has_key?(invalid.errors, :member_id)

    valid =
      ArticleCoAuthorEvent.changeset(%ArticleCoAuthorEvent{}, %{attrs | type: :request_create})

    assert valid.valid?
  end

  test "member roster is manager-only and requests are scoped to manager or subject" do
    {_community, public, _article, owner} = mock_article(:post)
    article = load_article(public.id)
    {:ok, subject} = db_insert(:user)
    {:ok, stranger} = db_insert(:user)

    assert {:ok, _request} =
             CreateRequest.execute(
               article,
               subject,
               :invite,
               @base_permissions,
               owner,
               Ecto.UUID.generate()
             )

    assert {:ok, %{entries: [_]}} = Query.requests(article, subject, nil)
    assert {:ok, %{entries: []}} = Query.requests(article, stranger, nil)
    assert {:ok, %{entries: [_]}} = Query.requests(article, owner, nil)
    assert {:error, :permission_denied} = Query.members(article, stranger, nil)
    assert {:ok, %{entries: []}} = Query.members(article, owner, nil)
  end

  defp load_article(article_id), do: Repo.get!(Article, article_id) |> Repo.preload(:author)

  defp access_revision(user) do
    {:ok, revision, _} = NotificationAccess.authorize(user.id, [])
    revision
  end

  defp assert_access_sql(sql, recipients) do
    assert [%{verb: "INSERT", rows: ^recipients}] =
             Enum.filter(sql.queries, &(&1.source == "inbox_revisions"))

    assert [%{verb: "UPDATE"}] = Enum.filter(sql.queries, &(&1.source == "inbox_scans"))

    if System.get_env("MEH04_SOURCE_SQL") == "1" do
      IO.inspect({sql.requestId, SqlCapture.counts(sql.queries), sql.elapsedUs})

      sql.queries
      |> Enum.filter(fn query ->
        query.source in ["inbox_revisions", "inbox_scans"] or
          String.contains?(Map.get(query, :normalizedSql, ""), "FOR UPDATE")
      end)
      |> Enum.map(&Map.take(&1, [:source, :normalizedSql]))
      |> IO.inspect(label: "成员命令锁与修订 SQL")
    end
  end

  defp accept_invite(article, owner, subject) do
    {:ok, request} =
      CreateRequest.execute(
        article,
        subject,
        :invite,
        @base_permissions,
        owner,
        Ecto.UUID.generate()
      )

    {:ok, {_decided, member}} =
      DecideRequest.execute(
        article,
        request.id,
        request.revision,
        :accept,
        @base_permissions,
        subject,
        Ecto.UUID.generate()
      )

    member
  end

  defp article_events(article_id, subject_id) do
    Repo.all(
      from(event in ArticleCoAuthorEvent,
        where: event.article_id == ^article_id and event.subject_user_id == ^subject_id
      )
    )
  end
end
