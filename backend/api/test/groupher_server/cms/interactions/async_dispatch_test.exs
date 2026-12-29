defmodule GroupherServer.Test.CMS.Interactions.AsyncDispatchTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.Model.{ConsumerProgress, ConsumerTodo, InteractionEvent}
  alias CMS.Outbox.{InteractionDispatcher, InteractionProgress, InteractionQueue}

  test "成功确认重置连续失败预算、保留失败代次，Preview 集合确认同样适用" do
    {_, post, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert {:ok, claims} = InteractionProgress.claim("preview")
    claim = Enum.find(claims, &(&1.target_ref == post.id))
    assert {:ok, :pending} = InteractionProgress.fail(claim, :transient)

    Repo.update_all(from(p in ConsumerProgress, where: p.id == ^claim.id),
      set: [available_at: DateTime.utc_now(:second)]
    )

    assert {:ok, claims} = InteractionProgress.claim("preview")
    current = Enum.find(claims, &(&1.id == claim.id))

    assert {:ok, :confirmed} =
             Repo.transact_result(fn ->
               InteractionProgress.confirm(current, current.requested)
             end)

    assert %{attempts: 0, failure_reason: nil, failure_generation: 1} =
             Repo.get!(ConsumerProgress, claim.id)

    assert {:ok, _} =
             CMS.Interactions.MemberPreviews.schedule(post.id, {"article", "upvote", "fixed"})

    assert {:ok, claims} = InteractionProgress.claim("preview")
    current = Enum.find(claims, &(&1.id == claim.id))
    assert {:ok, :pending} = InteractionProgress.fail(current, :transient)

    Repo.update_all(from(p in ConsumerProgress, where: p.id == ^claim.id),
      set: [available_at: DateTime.utc_now(:second)]
    )

    assert {:ok, _} = CMS.Interactions.MemberPreviews.run()

    assert %{attempts: 0, failure_reason: nil, failure_generation: 2} =
             Repo.get!(ConsumerProgress, claim.id)
  end

  test "集合就绪探针保留未到期与有效领取过滤" do
    {community, article, _, actor} = mock_article(:post)
    {_, other, _, _} = mock_article(:post, community, actor)
    assert {:ok, _} = CMS.Interactions.upvote(article, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.upvote(other, actor, Ecto.UUID.generate())
    assert {:ok, _} = InteractionDispatcher.dispatch()
    event = Repo.get_by!(InteractionEvent, article_ref: article.id, action: :add)
    refute event.wakeup_pending
    now = DateTime.utc_now(:second)
    analysis = "s2-ready-analysis-#{article.id}"
    ticket = "s2-ready-ticket-#{article.id}"
    absent = "s2-ready-absent-#{article.id}"

    # The ready probe is global to a consumer, so give this test's dispatched
    # rows unique consumer names inside its rollback-only transaction.
    for {existing, isolated} <- [{"analysis", analysis}, {"ticket", ticket}] do
      assert {1, _} =
               Repo.update_all(
                 from(t in ConsumerTodo,
                   where: t.event_id == ^event.id and t.consumer == ^existing
                 ),
                 set: [consumer: isolated]
               )
    end

    assert {:ok, ready} = InteractionQueue.ready_consumers([analysis, ticket, absent], now)
    assert ready == MapSet.new([analysis, ticket])

    assert {:ok, [claim]} = InteractionQueue.claim(analysis)
    assert claim.target_ref == article.id
    assert {:ok, ready} = InteractionQueue.ready_consumers([analysis, ticket], now)
    assert ready == MapSet.new([ticket])

    assert {:ok, ready} =
             InteractionQueue.ready_consumers([analysis, ticket], claim.lease_until)

    assert ready == MapSet.new([analysis, ticket])

    due = DateTime.add(claim.lease_until, 1, :second)

    assert {1, _} =
             Repo.update_all(
               from(t in ConsumerTodo,
                 where: t.target_ref == ^article.id and t.consumer == ^ticket
               ),
               set: [available_at: due]
             )

    assert {:ok, ready} = InteractionQueue.ready_consumers([analysis, ticket], claim.lease_until)
    assert ready == MapSet.new([analysis])
    assert {:ok, ready} = InteractionQueue.ready_consumers([analysis, ticket], due)
    assert ready == MapSet.new([analysis, ticket])
  end

  test "源事件可靠交接，Preview 每目标集合推进，迟到领取失效" do
    {_community, post, _, actor} = mock_article(:post)
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())
    assert {:ok, _} = CMS.Interactions.undo_upvote(post, actor, Ecto.UUID.generate())

    {:ok, count} = capture_dispatch_sql()
    assert count >= 2

    assert {:ok, 0} = InteractionDispatcher.dispatch()
    events = Repo.all(from(e in InteractionEvent, where: e.stable_target_ref == ^post.id))
    assert length(events) == 2 and Enum.all?(events, &(not &1.wakeup_pending))
    assert Enum.all?(events, &(String.at(&1.id, 14) == "7"))

    assert [:add, :remove] == Enum.sort(Enum.map(events, & &1.action))

    for event <- events do
      roles = ~w(analysis notification stats ticket)
      expected = if event.action == :add, do: ["achievement" | roles], else: roles

      assert Repo.all(
               from(t in ConsumerTodo,
                 where: t.event_id == ^event.id and t.target_ref == ^post.id,
                 order_by: t.consumer,
                 select: t.consumer
               )
             ) == Enum.sort(expected)
    end

    assert %{requested: 1, applied: 0} =
             Repo.get_by!(ConsumerProgress, consumer: "preview", target_ref: post.id)

    assert {:ok, targets} = InteractionQueue.targets("stats")
    assert Enum.any?(targets, &(&1.target_ref == post.id))

    assert {:ok, previews} = InteractionProgress.claim("preview")
    preview = Enum.find(previews, &(&1.target_ref == post.id))
    assert preview.requested == 1
    assert {:ok, _} = CMS.Interactions.upvote(post, actor, Ecto.UUID.generate())

    # An old-format, lower UUID may become visible after newer IDs completed.
    older_id = "00000000-0000-4000-8000-000000000001"

    assert {1, _} =
             Repo.update_all(
               from(e in InteractionEvent,
                 where: e.stable_target_ref == ^post.id and e.wakeup_pending
               ),
               set: [id: older_id]
             )

    assert {:ok, count} = InteractionDispatcher.dispatch()
    refute Repo.get!(InteractionEvent, older_id).wakeup_pending
    assert count >= 1

    assert {:ok, :confirmed} =
             Repo.transact_result(fn -> InteractionProgress.confirm(preview, 1) end)

    assert %{requested: 2, applied: 1} = Repo.get!(ConsumerProgress, preview.id)
    assert {:ok, previews} = InteractionProgress.claim("preview")
    next_preview = Enum.find(previews, &(&1.target_ref == post.id))

    assert {:error, :stale_interaction_progress} =
             Repo.transact_result(fn -> InteractionProgress.confirm(preview, 1) end)

    assert {:ok, :confirmed} =
             Repo.transact_result(fn -> InteractionProgress.confirm(next_preview, 2) end)

    assert %{requested: 2, applied: 2, oldest_pending_at: nil} =
             Repo.get!(ConsumerProgress, preview.id)

    consumer = "analysis_fixture_#{post.id}"

    Repo.update_all(
      from(t in ConsumerTodo, where: t.target_ref == ^post.id and t.consumer == "analysis"),
      set: [consumer: consumer]
    )

    assert {:ok, [first]} = InteractionQueue.claim(consumer, 1)
    assert {:ok, :confirmed} = Repo.transact_result(fn -> InteractionQueue.confirm(first) end)
    assert {:ok, [expired]} = InteractionQueue.claim(consumer, 1)

    Repo.update_all(from(t in ConsumerTodo, where: t.id == ^expired.id),
      set: [lease_until: DateTime.add(DateTime.utc_now(:second), -1, :second)]
    )

    assert {:ok, 1} = InteractionQueue.recover(consumer)
    assert {:ok, [renewed]} = InteractionQueue.claim(consumer, 1)
    assert renewed.id == expired.id and renewed.generation > expired.generation

    assert {:error, :stale_interaction_claim} =
             Repo.transact_result(fn -> InteractionQueue.confirm(expired) end)

    assert {:ok, :pending} = InteractionQueue.fail(renewed, :induced_failure)

    assert %{
             attempts: 1,
             failure_reason: "induced_failure",
             status: :pending,
             available_at: available_at,
             updated_at: updated_at
           } = Repo.get!(ConsumerTodo, renewed.id)

    assert DateTime.diff(available_at, updated_at, :second) == 1

    # 固定本例的退避窗口，避免跨秒调度把旧任务变成可领取。
    assert {1, _} =
             Repo.update_all(from(t in ConsumerTodo, where: t.id == ^renewed.id),
               set: [available_at: DateTime.add(DateTime.utc_now(:second), 60, :second)]
             )

    assert {:ok, [other]} = InteractionQueue.claim(consumer, 1)
    refute other.id == renewed.id
    assert {:ok, :confirmed} = Repo.transact_result(fn -> InteractionQueue.confirm(other) end)
  end

  defp capture_dispatch_sql do
    ref = make_ref()
    handler = {__MODULE__, ref}
    event = Keyword.fetch!(Repo.config(), :telemetry_prefix) ++ [:query]

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _, _, metadata, {pid, reference} ->
          if self() == pid do
            send(pid, {reference, metadata.query})
          end
        end,
        {self(), ref}
      )

    try do
      result = InteractionDispatcher.dispatch()
      queries = drain(ref, [])

      assert Enum.count(queries, &(&1 =~ "INSERT INTO" and &1 =~ "interaction_todos")) == 1

      assert Enum.count(queries, &(&1 =~ "INSERT INTO" and &1 =~ "interaction_consumer_progress")) ==
               2

      assert Enum.count(
               queries,
               &(String.starts_with?(&1, "UPDATE ") and &1 =~ "interaction_events")
             ) == 1

      result
    after
      :telemetry.detach(handler)
    end
  end

  defp drain(ref, queries) do
    receive do
      {^ref, query} -> drain(ref, [query | queries])
    after
      0 -> Enum.reverse(queries)
    end
  end
end
