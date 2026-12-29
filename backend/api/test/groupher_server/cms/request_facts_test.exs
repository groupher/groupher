defmodule GroupherServer.Test.CMS.RequestFactsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Messaging, Performance, Repo}
  alias CMS.Articles.CoAuthors.Commands.{CancelRequest, CreateRequest, DecideRequest}
  alias CMS.Communities.Admins.Requests.Commands, as: Admin
  alias CMS.Model.{Article, CommunityAdmin}
  alias CMS.RequestFacts
  alias EventHub.{Runner, WorkItems}
  alias EventHub.Model.{Event, WorkItem}
  alias Performance.SqlCapture

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup tags do
    key = :request_fact_joint
    prior = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    if tags[:committed], do: %{}, else: article_fixture()
  end

  defp article_fixture do
    {_community, public, _article, owner} = mock_article(:post)
    article = Repo.get!(Article, public.id) |> Repo.preload(:author)
    {:ok, subject} = db_insert(:user)
    %{article: article, owner: owner, subject: subject}
  end

  test "真实邀请交接、原名单、原时间及标读后终止", ctx do
    {:ok, request} =
      CreateRequest.execute(
        ctx.article,
        ctx.subject,
        :invite,
        %{"article.read_draft" => true},
        ctx.owner,
        Ecto.UUID.generate()
      )

    [created] = events(request.id)
    {result, trace} = SqlCapture.capture("request", "delivery", fn -> consume(created) end)
    assert {:ok, [%{status: :completed}]} = result

    IO.inspect({SqlCapture.counts(trace.queries)["sql-count"], trace.elapsedUs},
      label: "request inbox SQL"
    )

    assert {:ok, %{entries: [%{id: id, read_ref: ref}]}} =
             Messaging.inbox_page(ctx.subject.id, :notification, 10, nil)

    assert {:ok, %{request_status: "pending"}} =
             Messaging.inbox_detail(ctx.subject.id, Integer.to_string(id))

    assert {:error, _} = Messaging.inbox_detail(ctx.owner.id, Integer.to_string(id))
    assert {:error, _} = Messaging.confirm_inbox(ctx.owner.id, ref)
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.subject.id)
    assert {:ok, %{affected_count: 1}} = Messaging.confirm_inbox(ctx.subject.id, ref)
    assert {:ok, %{affected_count: 0}} = Messaging.confirm_inbox(ctx.subject.id, ref)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.subject.id)

    assert {:ok, {_, nil}} =
             DecideRequest.execute(
               ctx.article,
               request.id,
               1,
               :reject,
               nil,
               ctx.subject,
               Ecto.UUID.generate()
             )

    [%{id: original_id}, decision] = events(request.id)
    assert original_id == created.id
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.subject.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_detail(ctx.subject.id, Integer.to_string(id))
    assert {:ok, [%{status: :completed}]} = consume(decision)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.subject.id)
    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.owner.id)
  end

  test "管理员原邀请只交付原收件人，结果先到终结旧提醒", ctx do
    site = admin_site(ctx.owner)

    {:ok, request} =
      Admin.Create.execute(
        site,
        ctx.subject,
        :invite,
        %{"doc.queue.write" => true},
        ctx.owner,
        Ecto.UUID.generate()
      )

    [created] = events(request.id)

    assert {:ok, _} =
             Admin.Decide.execute(
               site,
               request.id,
               1,
               :reject,
               nil,
               ctx.subject,
               Ecto.UUID.generate()
             )

    [^created, result] = events(request.id)
    assert {:ok, [%{status: :completed}]} = consume(result)
    assert {:ok, [%{status: :completed}]} = consume(created)
    assert {:ok, %{entries: []}} = Messaging.inbox_page(ctx.subject.id, :notification, 10, nil)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.owner.id)
    assert {:ok, %{unread_total_count: 0}} = Messaging.inbox_summary(ctx.subject.id)
  end

  test "管理员收件人核验缺少原发生时拒绝读及标读", ctx do
    site = admin_site(ctx.owner)

    {:ok, request} =
      Admin.Create.execute(
        site,
        ctx.subject,
        :invite,
        %{"doc.queue.write" => true},
        ctx.owner,
        Ecto.UUID.generate()
      )

    [created] = events(request.id)
    assert {:ok, [%{status: :completed}]} = consume(created)

    assert {:ok, %{entries: [%{read_ref: ref}]}} =
             Messaging.inbox_page(ctx.subject.id, :notification, 10, nil)

    assert {:ok, %{unread_total_count: 1}} = Messaging.inbox_summary(ctx.subject.id)
    tampered = Map.put(created.payload, "recipient_id", ctx.owner.id)
    Repo.update_all(from(e in Event, where: e.id == ^created.id), set: [payload: tampered])
    assert {:error, _} = Messaging.inbox_page(ctx.subject.id, :notification, 10, nil)
    assert {:error, _} = Messaging.inbox_summary(ctx.subject.id)
    assert {:error, _} = Messaging.confirm_inbox(ctx.subject.id, ref)
  end

  defp consume(event) do
    registry = RequestFacts.registry!()
    assert {:ok, _} = EventHub.handoff(registry, event.id, %{})
    work = Repo.get_by!(WorkItem, event_id: event.id, listener_key: "cms_request_notice")
    {:ok, claim} = WorkItems.claim(work.id)
    Runner.run(registry, :cms_request_notice, [claim])
  end

  test "共同作者原命令只登记一次，替代后旧邀请不再有效", ctx do
    command = Ecto.UUID.generate()

    create = fn ->
      CreateRequest.execute(
        ctx.article,
        ctx.subject,
        :invite,
        %{"article.read_draft" => true},
        ctx.owner,
        command
      )
    end

    {result, sql} = SqlCapture.capture("request", "co_author", create)
    assert {:ok, request} = result

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "co-author request SQL"
    )

    assert {:ok, replay} = create.()
    assert request.id == replay.id
    [created] = events(request.id)
    assert {:ok, %{state: :current, fact: original}} = RequestFacts.source(created.id)
    assert original.recipient_id == ctx.subject.id
    assert original.actor_id == ctx.owner.id
    assert original.occurred_at == request.inserted_at
    assert original.source == {:request, :article_co_author, request.id, 1, :created, :invite}
    assert original.scope == {:shared, 0}
    refute Map.has_key?(created.payload, "proposed_permissions")

    assert {:ok, original_event} =
             EventHub.source_event(RequestFacts.registry!(), created.id, :cms_request_recorded, 1)

    assert {:error, :event_conflict} =
             Repo.transact_result(fn ->
               payload = %{original_event.payload | operation_ref: Ecto.UUID.generate()}
               meta = %{original_event.meta | operation_ref: payload.operation_ref}
               EventHub.persist(RequestFacts.registry!(), :cms_request_recorded, 1, payload, meta)
             end)

    assert {:ok, %{state: :current, fact: ^original}} = RequestFacts.source(created.id)

    assert {:ok, {decided, nil}} =
             DecideRequest.execute(
               ctx.article,
               request.id,
               request.revision,
               :reject,
               nil,
               ctx.subject,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             DecideRequest.execute(
               ctx.article,
               request.id,
               request.revision,
               :reject,
               nil,
               ctx.subject,
               Ecto.UUID.generate()
             )

    assert [^created, result] = events(request.id)
    assert {:ok, %{state: :superseded, fact: ^original}} = RequestFacts.source(created.id)
    assert {:ok, %{state: :current, fact: fact}} = RequestFacts.source(result.id)
    assert fact.recipient_id == ctx.owner.id
    assert fact.actor_id == ctx.subject.id
    assert fact.occurred_at == decided.decided_at
    assert fact.source == {:request, :article_co_author, request.id, 2, :decided, :result}
    refute Repo.exists?(from(e in CMS.Outbox.Event, where: e.resource_id == ^request.id))
  end

  test "申请撤回后保留原收件人且拒绝补认", ctx do
    assert {:ok, request} =
             CreateRequest.execute(
               ctx.article,
               ctx.subject,
               :apply,
               %{},
               ctx.subject,
               Ecto.UUID.generate()
             )

    [created] = events(request.id)
    assert {:ok, %{fact: original}} = RequestFacts.source(created.id)
    assert original.recipient_id == ctx.owner.id

    assert {:ok, cancelled} =
             CancelRequest.execute(
               ctx.article,
               request.id,
               request.revision,
               ctx.subject,
               Ecto.UUID.generate()
             )

    assert [^created, result] = events(request.id)
    assert {:ok, %{state: :superseded, fact: ^original}} = RequestFacts.source(created.id)
    assert {:ok, %{state: :current, fact: fact}} = RequestFacts.source(result.id)
    assert fact.source == {:request, :article_co_author, request.id, 2, :cancelled, :result}
    assert fact.occurred_at == cancelled.cancelled_at
  end

  test "请求和事件一起回滚，重试后到期与替代各自保留", ctx do
    command = Ecto.UUID.generate()

    create = fn ->
      CreateRequest.execute(ctx.article, ctx.subject, :invite, %{}, ctx.owner, command)
    end

    assert {:error, {request_id, id}} =
             Repo.transact_result(fn ->
               assert {:ok, request} = create.()
               [event] = events(request.id)
               {:error, {request.id, event.id}}
             end)

    refute Repo.get(Event, id)
    refute Repo.get(CMS.Model.ArticleCoAuthorRequest, request_id)
    assert {:ok, old} = create.()
    [original] = events(old.id)

    Repo.update!(
      Ecto.Changeset.change(old, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, %{state: :superseded}} = RequestFacts.source(original.id)

    assert {:ok, fresh} =
             CreateRequest.execute(
               ctx.article,
               ctx.subject,
               :invite,
               %{},
               ctx.owner,
               Ecto.UUID.generate()
             )

    refute old.id == fresh.id
    assert [^original, first, second] = events(old.id)

    for event <- [first, second] do
      assert {:ok, %{state: :current, fact: fact}} = RequestFacts.source(event.id)
      assert fact.actor_id == nil
      assert fact.source == {:request, :article_co_author, old.id, 2, :expired, :result}
    end

    [created] = events(fresh.id)
    assert {:ok, %{state: :current}} = RequestFacts.source(created.id)
  end

  test "管理员邀请的旧创建已终止，原社区和收件人不变", ctx do
    site = admin_site(ctx.owner)
    operation = Ecto.UUID.generate()

    create = fn ->
      Admin.Create.execute(
        site,
        ctx.subject,
        :invite,
        %{"doc.queue.write" => true},
        ctx.owner,
        operation
      )
    end

    {result, sql} = SqlCapture.capture("request", "community_admin", create)
    assert {:ok, request} = result

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "admin request SQL"
    )

    assert {:ok, replay} = create.()
    assert replay.id == request.id
    [created] = events(request.id)
    assert created.payload["target_ref"] == site.ref
    assert {:ok, %{fact: first, state: :current}} = RequestFacts.source(created.id)
    assert first.scope == {:community, site.id}
    assert first.source == {:request, :community_admin, request.id, 1, :created, :invite}
    assert first.recipient_id == ctx.subject.id
    refute Map.has_key?(created.payload, "proposed_permissions")

    assert {:error, _} =
             Admin.Decide.execute(
               site,
               request.id,
               1,
               :reject,
               nil,
               ctx.owner,
               Ecto.UUID.generate()
             )

    command = Ecto.UUID.generate()

    decide = fn ->
      Admin.Decide.execute(site, request.id, 1, :reject, nil, ctx.subject, command)
    end

    assert {:ok, decided} = decide.()
    assert {:ok, _} = decide.()
    assert [^created, result] = events(request.id)
    assert {:ok, %{fact: ^first, state: :superseded}} = RequestFacts.source(created.id)
    assert {:ok, %{fact: fact, state: :current}} = RequestFacts.source(result.id)
    assert fact.occurred_at == decided.decided_at
    assert fact.source == {:request, :community_admin, request.id, 2, :decided, :result}
    assert fact.recipient_id == ctx.owner.id
    refute Repo.exists?(from(e in CMS.Outbox.Event, where: e.resource_id == ^request.id))
  end

  test "管理员申请和撤回保留原名单，回滚不留可消费事件", ctx do
    site = admin_site(ctx.owner)
    command = Ecto.UUID.generate()

    create = fn ->
      Admin.Create.execute(site, ctx.subject, :apply, %{}, ctx.subject, command)
    end

    assert {:error, {request, id}} =
             Repo.transact_result(fn ->
               assert {:ok, request} = create.()
               [event] = events(request.id)
               {:error, {request.id, event.id}}
             end)

    refute Repo.get(Event, id)
    refute Repo.get(CMS.Model.CommunityAdminRequest, request)
    assert {:ok, request} = create.()
    [created] = events(request.id)
    assert {:ok, %{fact: original}} = RequestFacts.source(created.id)
    assert original.recipient_id == ctx.owner.id

    assert {:ok, cancelled} =
             Admin.Cancel.execute(site, request.id, 1, ctx.subject, Ecto.UUID.generate())

    assert [^created, result] = events(request.id)
    assert {:ok, %{state: :superseded}} = RequestFacts.source(created.id)
    assert {:ok, %{fact: fact}} = RequestFacts.source(result.id)
    assert fact.occurred_at == cancelled.cancelled_at
    assert fact.source == {:request, :community_admin, request.id, 2, :cancelled, :result}
  end

  test "到期替代以原 ID 分离，仅向实际收件人登记系统发生", ctx do
    site = admin_site(ctx.owner)

    create = fn ->
      Admin.Create.execute(site, ctx.subject, :apply, %{}, ctx.subject, Ecto.UUID.generate())
    end

    assert {:ok, old} = create.()
    [created] = events(old.id)

    Repo.update!(
      Ecto.Changeset.change(old, expires_at: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, fresh} = create.()
    refute old.id == fresh.id
    assert [^created, first, second] = events(old.id)
    assert {:ok, %{state: :superseded}} = RequestFacts.source(created.id)

    assert Enum.sort([first.payload["recipient_id"], second.payload["recipient_id"]]) ==
             Enum.sort([ctx.owner.id, ctx.subject.id])

    for event <- [first, second] do
      refute Map.has_key?(event.payload, "actor_id")
      assert {:ok, %{fact: fact}} = RequestFacts.source(event.id)
      assert fact.source == {:request, :community_admin, old.id, 2, :expired, :result}
    end

    assert [replacement] = events(fresh.id)
    assert {:ok, %{state: :current}} = RequestFacts.source(replacement.id)
  end

  @tag :committed
  @tag skip: System.get_env("TEST_ADMIN_ISOLATED") != "1"
  test "独立连接并发邀请只登记一个原请求和一份来源" do
    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      {:ok, owner} = db_insert(:user)
      {:ok, subject} = db_insert(:user)
      site = admin_site(owner)

      tasks =
        for _ <- 1..2 do
          Task.async(fn ->
            Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
              Admin.Create.execute(site, subject, :invite, %{}, owner, Ecto.UUID.generate())
            end)
          end)
        end

      assert [{:ok, first}, {:ok, second}] = Task.await_many(tasks, 20_000)
      assert first.id == second.id
      [created] = events(first.id)
      assert {:ok, %{state: :current, fact: fact}} = RequestFacts.source(created.id)
      assert fact.recipient_id == subject.id
      refute Repo.exists?(from(e in CMS.Outbox.Event, where: e.resource_id == ^first.id))
    end)
  end

  defp admin_site(owner) do
    {:ok, site} = mock_community(owner)
    member = Repo.get_by!(CommunityAdmin, community_id: site.id, user_id: owner.id)
    Repo.update!(Ecto.Changeset.change(member, is_lord: true))
    site
  end

  defp events(id) do
    Repo.all(
      from(e in Event, where: e.type == "cms_request_recorded" and e.payload["request_id"] == ^id)
    )
    |> Enum.sort_by(&{&1.payload["revision"], &1.payload["recipient_id"]})
  end
end
