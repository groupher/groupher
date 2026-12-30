defmodule GroupherServer.CMS.Comments.NoticeReviewBatchTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.EventHub
  alias EventHub.Model.{Event, Retirement}
  alias CMS.Comments.{NoticeDelivery, NoticeFact, NoticeOutbox, NoticeReview}
  alias CMS.Outbox.Event, as: OutboxEvent

  setup do
    {site, first, _, owner} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, owner)
    %{ids: [first.id, second.id], site: site, operation: Ecto.UUID.generate()}
  end

  test "复核首页独立交接，重放保持原始事件、时间和唤醒", ctx do
    assert {:ok, _} = recheck(ctx, ctx.ids ++ ctx.ids)
    events = pages(ctx)
    assert length(events) == 2

    for event <- events do
      id = event.payload["article_ref"]
      assert id in ctx.ids
      assert event.payload["community_id"] == ctx.site.id
      assert event.business_key == Jason.encode!([id, id, ctx.operation, "first"])
      assert event.suboperation_ref == id
      assert event.dispatch_status == :dispatched
      assert event.handoff == %{"unused" => true}
      assert event.attempts == 1

      assert [%{data: %{"origin_ref" => origin}}] =
               Repo.all_by(OutboxEvent, event: "comment.inbox_delivery", resource_id: event.id)

      assert origin == event.id
    end

    assert {:ok, _} = recheck(ctx, Enum.reverse(ctx.ids))
    assert pages(ctx) == events
    assert length(Repo.all_by(OutboxEvent, operation_ref: ctx.operation)) == 2
  end

  test "同一业务键的社区事实不一致时整批回滚", ctx do
    [first, second] = ctx.ids
    assert {:ok, _} = recheck(ctx, [second])
    original = pages(ctx)
    other = %{ctx | site: %{ctx.site | id: ctx.site.id + 1}}
    assert {:error, :event_conflict} = recheck(other, [first, second])
    assert pages(ctx) == original
    assert length(Repo.all_by(OutboxEvent, operation_ref: ctx.operation)) == 1
  end

  test "混合路由只唤醒旧 Outbox，重放保持原作业身份", ctx do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    env = Application.fetch_env!(:groupher_server, :env)
    on_exit(fn -> Application.put_env(:groupher_server, :env, env) end)
    Application.put_env(:groupher_server, :env, :dev)

    listener =
      EventHub.assemble_fixture!(
        [NoticeFact, NoticeDelivery, NoticeReview],
        [post_comment_notice: :runner, post_comment_review: :runner],
        [
          post_comment_started: "原创建范围锚点",
          post_comment_opened: "首次可见凭据",
          doc_comment_notice_deferred: "原 Doc 等待凭据"
        ],
        [],
        %{instance: "meh-07", build: "comment-v2"}
      )

    [old, live] = ctx.ids

    assert {:ok, [legacy, active] = events} =
             Repo.transact_result(fn ->
               inputs = [{old, EventHub.comment_outbox!()}, {live, listener}]

               events =
                 for {id, registry} <- inputs do
                   data = %{
                     article_ref: id,
                     target_ref: id,
                     change_ref: ctx.operation,
                     cursor: "first",
                     community_id: ctx.site.id
                   }

                   meta = %EventHub.Meta{
                     operation_ref: ctx.operation,
                     suboperation_ref: id,
                     occurred_at: DateTime.utc_now(:second)
                   }

                   assert {:ok, event} =
                            EventHub.persist(registry, :post_comment_review_page, 1, data, meta)

                   event
                 end

               assert {:ok, :pass} = NoticeOutbox.handoff_batch(events)
               {:ok, events}
             end)

    assert %{dispatch_status: :dispatched, attempts: 1} = Repo.get!(Event, legacy.id)
    assert %{dispatch_status: :pending, attempts: 0} = Repo.get!(Event, active.id)

    assert [%{resource_id: origin} = outbox] =
             Repo.all_by(OutboxEvent, operation_ref: ctx.operation)

    assert origin == legacy.id
    assert [job] = wakeups(outbox.id)

    assert {:ok, :pass} =
             Repo.transact_result(fn -> NoticeOutbox.handoff_batch(Enum.reverse(events)) end)

    assert [^job] = wakeups(outbox.id)
    assert [^outbox] = Repo.all_by(OutboxEvent, operation_ref: ctx.operation)
    assert Repo.get!(Event, legacy.id).attempts == 1
  end

  test "退役身份拒绝重提并回滚同批其他原事实", ctx do
    [_, retired] = ctx.ids
    key = Jason.encode!([retired, retired, ctx.operation, "first"])

    Repo.insert!(%Retirement{
      event_id: Ecto.UUID.generate(),
      event_type: "post_comment_review_page",
      key_digest: :crypto.hash(:sha256, key)
    })

    assert {:error, :expired_fact} = recheck(ctx, ctx.ids)
    assert pages(ctx) == []
    assert Repo.all_by(OutboxEvent, operation_ref: ctx.operation) == []
  end

  defp wakeups(id) do
    Repo.all(from(job in Oban.Job, where: fragment("?->>'event_id' = ?", job.args, ^id)))
  end

  defp recheck(ctx, ids) do
    Repo.transact_result(fn ->
      NoticeFact.recheck_docs_in_transaction(ids, ctx.site.id, ctx.operation)
    end)
  end

  defp pages(ctx) do
    Repo.all_by(Event, type: "post_comment_review_page", operation_ref: ctx.operation)
    |> Enum.sort_by(& &1.id)
  end
end
