defmodule GroupherServer.Test.CMS.Review.SourceTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.{CMS, EventHub, Jobs, Performance, Repo, ReviewBot}
  alias ReviewBot.Model.ReviewBotConfig

  alias CMS.Model.{
    ArtimentReview,
    ArticlePublic,
    ArticleWorkingCopy,
    CommandReceipt,
    CommunityAdmin
  }

  alias EventHub.{Model, Runner, WorkItems}
  alias Performance.SqlCapture

  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    scopes = Application.get_env(:groupher_server, :event_hub_live_scopes, [])

    on_exit(fn ->
      Application.put_env(:groupher_server, :event_hub_live_scopes, scopes)
      EventHub.install_registry!()
    end)

    {community, article, _, author} = mock_article(:post)
    {:ok, reviewer} = db_insert(:user)

    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      community_id: community.id,
      user_id: reviewer.id,
      permissions: %{"review.decide" => true}
    })
    |> Repo.insert!()

    Application.put_env(:groupher_server, :event_hub_live_scopes, [:review])
    registry = EventHub.install_registry!()

    %{
      community: community,
      article: article,
      reviewer: reviewer,
      registry: registry,
      author: author
    }
  end

  test "原命令及重放仅登记一次，核实原任务后确认", ctx do
    command = Ecto.UUID.generate()
    run = fn -> recheck(ctx, command) end
    {result, sql} = SqlCapture.capture("review", "source", run)
    assert {:ok, %{request_count: 1}} = result

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "review source SQL"
    )

    assert {:ok, _} = run.()
    {request, source} = original(command)
    assert source.occurred_at == request.inserted_at
    assert source.operation_ref == request.operation_ref

    assert source.payload == %{
             "request_id" => request.id,
             "article_id" => ctx.article.id,
             "scope_ref" => ctx.community.id,
             "operation_ref" => request.operation_ref
           }

    refute outbox(request.id)
    assert {:ok, _} = EventHub.handoff(ctx.registry, source.id, %{})
    work = Repo.get_by!(Model.WorkItem, event_id: source.id)
    assert {:ok, claim} = WorkItems.claim(work.id)

    {delivery, sql} =
      SqlCapture.capture("review", "handoff", fn ->
        Runner.run(ctx.registry, :review_handoff, [claim])
      end)

    IO.inspect({SqlCapture.counts(sql.queries)["sql-count"], sql.elapsedUs},
      label: "review handoff SQL"
    )

    assert {:ok, [%{status: :completed}]} = delivery
    assert {:error, :stale_claim} = Runner.run(ctx.registry, :review_handoff, [claim])
    assert %{status: :waiting, data: %{"directed" => "v1"}} = event = outbox(request.id)
    assert Jobs.directed_registered?(Jobs.CMSArtimentReview, event.id)
    assert {:ok, _} = recheck(ctx, command)
    assert outbox(request.id) == event
    assert Repo.get!(ArtimentReview, request.id).state == :queued
  end

  test "事务回滚不留私密输入、事件或工作，旧请求迟到拒绝交接", ctx do
    command = Ecto.UUID.generate()

    assert {:error, {request_id, source_id}} =
             Repo.transact_result(fn ->
               assert {:ok, _} = recheck(ctx, command)
               {request, event} = original(command)
               {:error, {request.id, event.id}}
             end)

    refute Repo.get(ArtimentReview, request_id)
    refute Repo.get(Model.Event, source_id)
    refute outbox(request_id)
    assert {:ok, _} = recheck(ctx, command)
    {old, event} = original(command)
    assert {:ok, _} = recheck(ctx, Ecto.UUID.generate())
    assert {:ok, [%{status: :failed}]} = consume(ctx.registry, event.id)
    refute outbox(old.id)
  end

  test "原请求过期或工作登记未完成时不得确认", ctx do
    command = Ecto.UUID.generate()
    assert {:ok, _} = recheck(ctx, command)
    {request, event} = original(command)

    Repo.update!(
      Ecto.Changeset.change(request,
        payload_expires_at: DateTime.add(DateTime.utc_now(:second), -1)
      )
    )

    assert {:ok, [%{status: :failed}]} = consume(ctx.registry, event.id)
    refute outbox(request.id)

    next = Ecto.UUID.generate()
    assert {:ok, _} = recheck(ctx, next)
    {request, event} = original(next)
    assert {:ok, loaded} = EventHub.verify_source(event)
    meta = EventHub.Event.callback_meta(loaded)

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn ->
               CMS.Review.Source.verify_handoff(loaded, meta)
             end)

    refute outbox(request.id)
  end

  test "关闭范围后只走旧路径，不以登记失败回退", ctx do
    Application.put_env(:groupher_server, :event_hub_live_scopes, [])
    EventHub.install_registry!()
    command = Ecto.UUID.generate()
    assert {:ok, _} = recheck(ctx, command)
    ref = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    request = Repo.get_by!(ArtimentReview, operation_ref: ref)
    assert %{data: %{"request_id" => id}} = old = outbox(request.id)
    assert id == request.id
    refute Map.has_key?(old.data, "directed")
    refute Repo.get_by(Model.Event, operation_ref: ref, type: "artiment_review_registered")
  end

  test "文章编辑与发布原事务逐作用域登记来源", ctx do
    article = Repo.get!(CMS.Model.Article, ctx.article.id)
    public = Repo.get_by!(ArticlePublic, article_id: article.id)
    work = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    body = mock_body_bag(mock_rich_text("更新审核来源正文"))

    assert {:ok, edited} =
             CMS.Articles.save_working_copy(
               article,
               ctx.community,
               work.id,
               %{body_bag: body},
               work.revision,
               ctx.author,
               Ecto.UUID.generate()
             )

    command = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               ctx.community,
               %{working_copy_id: work.id, revision: edited.revision},
               public.snapshot_id,
               ctx.author,
               command
             )

    ref = Repo.get_by!(CommandReceipt, command_id: command).operation_ref
    requests = Repo.all(from(r in ArtimentReview, where: r.operation_ref == ^ref))
    assert length(requests) == 2

    for request <- requests do
      source = Repo.get_by!(Model.Event, operation_ref: ref, suboperation_ref: request.id)
      assert source.payload["scope_ref"] == (request.community_id || 0)
      refute outbox(request.id)
    end
  end

  test "首次发布的阻断与审核来源同事务，原范围不泄露私密输入", ctx do
    assert {:ok, %{community: config}} = ReviewBot.configs_for_target(ctx.community.id, :article)

    config
    |> ReviewBotConfig.changeset(%{review_mode: :ai_first, version: config.version + 1})
    |> Repo.update!()

    attrs = mock_attrs(:post, %{community_id: ctx.community.id, author: %{user: ctx.author}})
    command = Ecto.UUID.generate()

    publish = fn ->
      CMS.Articles.create_and_publish_article(ctx.community, :post, attrs, ctx.author,
        command_id: command
      )
    end

    assert {:ok, %{article: article}} = publish.()
    assert {:ok, _} = publish.()
    ref = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    hold =
      Repo.get_by!(CMS.Model.ArticleReviewBlock,
        article_id: article.id,
        community_id: ctx.community.id,
        type: :ai_review_hold
      )

    source =
      Repo.get_by!(Model.Event, operation_ref: ref, suboperation_ref: hold.artiment_review_id)

    assert source.payload["scope_ref"] == ctx.community.id

    assert Map.keys(source.payload) |> Enum.sort() ==
             ~w(article_id operation_ref request_id scope_ref)

    refute outbox(hold.artiment_review_id)
    assert {:ok, [%{status: :completed}]} = consume(ctx.registry, source.id)
    assert %{data: %{"directed" => "v1"}} = outbox(hold.artiment_review_id)
  end

  test "原事实交接后，丢失的任务只由原 Jobs 修复", ctx do
    command = Ecto.UUID.generate()
    assert {:ok, _} = recheck(ctx, command)
    {request, source} = original(command)
    assert {:ok, _} = EventHub.handoff(ctx.registry, source.id, %{})
    work = Repo.get_by!(Model.WorkItem, event_id: source.id)
    assert {:ok, claim} = WorkItems.claim(work.id)
    assert {:ok, [%{status: :completed}]} = Runner.run(ctx.registry, :review_handoff, [claim])
    assert {:ok, _} = EventHub.handoff(ctx.registry, source.id, %{})
    event = outbox(request.id)
    jobs = from(j in Oban.Job, where: j.args["event_id"] == ^event.id)
    assert Repo.aggregate(jobs, :count) == 1
    Repo.delete_all(jobs)
    assert {:ok, loaded} = EventHub.verify_source(source)
    meta = EventHub.Event.callback_meta(loaded)

    assert {:error, :handoff_unverified} =
             Repo.transact_result(fn ->
               CMS.Review.Source.verify_handoff(loaded, meta)
             end)

    Repo.update!(
      Ecto.Changeset.change(event, available_at: DateTime.add(DateTime.utc_now(:second), -600))
    )

    previous = Application.get_env(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)

    try do
      reconcile_until_registered(jobs)
      assert {:ok, _} = EventHub.handoff(ctx.registry, source.id, %{})
      assert Repo.aggregate(jobs, :count) == 1

      assert {:ok, :registered} =
               Repo.transact_result(fn ->
                 CMS.Review.Source.verify_handoff(loaded, meta)
               end)

      assert Repo.get!(Model.WorkItem, work.id).status == :completed
    after
      Application.put_env(:groupher_server, :env, previous)
    end
  end

  defp reconcile_until_registered(jobs) do
    assert {:ok, %{repaired: repaired}} = CMS.reconcile_outbox_schedules()

    unless Repo.exists?(jobs) do
      assert repaired > 0, "补扫已无进展，夹具任务仍未登记"
      reconcile_until_registered(jobs)
    end
  end

  defp recheck(ctx, command) do
    CMS.recheck_review_target(
      "article:#{ctx.article.id}",
      "community:#{ctx.community.id}",
      ctx.reviewer,
      command
    )
  end

  defp original(command) do
    ref = Repo.get_by!(CommandReceipt, command_id: command).operation_ref

    {Repo.get_by!(ArtimentReview, operation_ref: ref),
     Repo.get_by!(Model.Event, type: "artiment_review_registered", operation_ref: ref)}
  end

  defp outbox(id) do
    Repo.get_by(CMS.Outbox.Event, event: "cms.artiment_review", resource_id: id)
  end

  defp consume(registry, id) do
    assert {:ok, _} = EventHub.handoff(registry, id, %{})
    work = Repo.get_by!(Model.WorkItem, event_id: id)
    assert {:ok, claim} = WorkItems.claim(work.id)
    Runner.run(registry, :review_handoff, [claim])
  end
end
