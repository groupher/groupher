defmodule GroupherServer.Test.CMS.RequestFactsTest do
  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, EventHub, Performance, Repo}
  alias CMS.Articles.CoAuthors.Commands.{CancelRequest, CreateRequest, DecideRequest}
  alias CMS.Model.Article
  alias CMS.RequestFacts
  alias EventHub.Model.Event
  alias Performance.SqlCapture

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    key = :request_fact_joint
    prior = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case prior do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    {_community, public, _article, owner} = mock_article(:post)
    article = Repo.get!(Article, public.id) |> Repo.preload(:author)
    {:ok, subject} = db_insert(:user)
    %{article: article, owner: owner, subject: subject}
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

  defp events(id) do
    Repo.all(
      from(e in Event, where: e.type == "cms_request_recorded" and e.payload["request_id"] == ^id)
    )
    |> Enum.sort_by(&{&1.payload["revision"], &1.payload["recipient_id"]})
  end
end
