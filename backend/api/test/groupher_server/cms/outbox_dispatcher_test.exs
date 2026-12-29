defmodule GroupherServer.Test.CMS.OutboxDispatcherTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Jobs}
  alias CMS.Outbox
  alias Outbox.{DedupeKey, Dispatcher, Event, PollInterval, ScheduleCheck}
  alias Jobs.{CMSOutboxComment, CMSOutboxArticle}

  setup do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    env = Application.fetch_env!(:groupher_server, :env)
    Application.put_env(:groupher_server, :env, :dev)
    on_exit(fn -> Application.put_env(:groupher_server, :env, env) end)
    :ok
  end

  test "appending and replaying an Article update persists one deferred intent" do
    attrs = attrs()

    assert {:ok, %Event{wakeup_pending: true} = event} =
             Repo.transact_result(fn -> Outbox.send(attrs) end)

    assert {:ok, %{id: id}} = Repo.transact_result(fn -> Outbox.send(attrs) end)
    assert id == event.id
    assert jobs(event) == []

    stale_at = DateTime.add(DateTime.utc_now(:second), -86_401, :second)
    Repo.update_all(from(row in Event, where: row.id == ^id), set: [available_at: stale_at])
    assert {:ok, _summary} = ScheduleCheck.reconcile()
    assert jobs(event) == []

    assert {:error, {:outbox_payload_conflict, ^id}} =
             Repo.transact_result(fn -> Outbox.send(%{attrs | data: data(101)}) end)

    assert {:ok, _count} = Dispatcher.dispatch()
    refute Repo.get!(Event, event.id).wakeup_pending
    assert [%Oban.Job{queue: "cms_outbox", worker: worker}] = jobs(event)
    assert worker == inspect(CMSOutboxArticle)
    assert {:ok, _count} = Dispatcher.dispatch()
    assert length(jobs(event)) == 1
  end

  test "rolling back the Article update leaves neither an event nor a wakeup" do
    assert {:error, event} =
             Repo.transaction(fn ->
               assert {:ok, event} = Outbox.send(attrs())
               Repo.rollback(event)
             end)

    refute Repo.get(Event, event.id)
    assert jobs(event) == []
  end

  test "a batch schedules each deferred event with its own registered worker" do
    article_id = Ecto.UUID.generate()

    comment = %{
      event: "comment.replied",
      worker: CMSOutboxComment,
      operation_ref: Ecto.UUID.generate(),
      dedupe_key: DedupeKey.encode([article_id, 12]),
      resource_type: "comment",
      resource_id: 12,
      data: %{article_id: article_id, community_id: 2, actor_id: 1},
      defer_wakeup: true
    }

    assert {:error, :outbox_worker_invalid} =
             Repo.transact_result(fn ->
               Outbox.send(%{comment | worker: CMSOutboxArticle})
             end)

    assert {:ok,
            [
              %Event{wakeup_pending: true} = article_event,
              %Event{wakeup_pending: true} = comment_event
            ]} =
             Repo.transact_result(fn ->
               with {:ok, article} <- Outbox.send(attrs()),
                    {:ok, comment} <- Outbox.send(comment) do
                 {:ok, [article, comment]}
               end
             end)

    assert jobs(article_event) == []
    assert jobs(comment_event) == []
    prioritize([article_event, comment_event])
    assert {:ok, _count} = Dispatcher.dispatch()
    assert [%Oban.Job{worker: worker}] = jobs(article_event)
    assert worker == inspect(CMSOutboxArticle)
    assert [%Oban.Job{worker: worker}] = jobs(comment_event)
    assert worker == inspect(CMSOutboxComment)
  end

  test "an unknown worker fails its event and leaves the rest of the batch dispatchable" do
    assert {:ok, invalid} = Repo.transact_result(fn -> Outbox.send(attrs()) end)
    assert {:ok, valid} = Repo.transact_result(fn -> Outbox.send(attrs()) end)

    Repo.update_all(from(event in Event, where: event.id == ^invalid.id),
      set: [worker: "UnknownOutboxWorker"]
    )

    prioritize([invalid, valid])
    assert {:ok, _count} = Dispatcher.dispatch()

    assert %Event{
             status: :failed,
             wakeup_pending: false,
             last_error_code: "outbox_worker_invalid",
             failure_generation: 1
           } = Repo.get!(Event, invalid.id)

    assert jobs(invalid) == []
    refute Repo.get!(Event, valid.id).wakeup_pending
    assert [%Oban.Job{}] = jobs(valid)
  end

  test "两个派发器的空闲间隔逐次翻倍并在 4 秒封顶" do
    for {initial, expected} <- [
          {200, [400, 800, 1_600, 3_200, 4_000, 4_000]},
          {250, [500, 1_000, 2_000, 4_000, 4_000, 4_000]}
        ] do
      assert Enum.scan(expected, initial, fn _, delay -> PollInterval.next_empty(delay) end) ==
               expected
    end
  end

  test "CMS 到期工作将下一次空批等待重置为 250 ms" do
    assert {:ok, event} = Repo.transact_result(fn -> Outbox.send(attrs()) end)
    prioritize([event])
    assert {:noreply, 250} = Dispatcher.handle_info(:dispatch, 4_000)
    assert length(jobs(event)) == 1
  end

  test "空轮询后提交的持久待办由下一轮交接，重启不会重复登记" do
    pid = start_supervised!(Dispatcher)
    :sys.get_state(pid)

    assert {:ok, event} = Repo.transact_result(fn -> Outbox.send(attrs()) end)
    assert_receive_job(event, System.monotonic_time(:millisecond) + 5_000)
    stop_supervised!(Dispatcher)

    pid = start_supervised!(Dispatcher)
    :sys.get_state(pid)
    refute Repo.get!(Event, event.id).wakeup_pending
    assert length(jobs(event)) == 1
  end

  test "a rolled-back handoff keeps the intent pending; concurrent dispatchers enqueue it once" do
    attrs = attrs()

    {:ok, event} =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transact_result(fn ->
          with {:ok, event} <- Outbox.send(attrs) do
            prioritize([event])
            {:ok, event}
          end
        end)
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(jobs_query(event))
        Repo.delete_all(from(e in Event, where: e.id == ^event.id))
      end)
    end)

    Sandbox.unboxed_run(Repo, fn ->
      assert {:error, :simulated_crash} =
               Repo.transaction(fn ->
                 assert {:ok, _count} = Dispatcher.dispatch()
                 refute Repo.get!(Event, event.id).wakeup_pending
                 assert length(jobs(event)) == 1
                 Repo.rollback(:simulated_crash)
               end)

      assert Repo.get!(Event, event.id).wakeup_pending
      assert jobs(event) == []
    end)

    parent = self()

    workers =
      for _ <- 1..2 do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :dispatch -> Dispatcher.dispatch()
            end
          end)
        end)
      end

    Enum.each(workers, fn task ->
      pid = task.pid
      assert_receive {:ready, ^pid}, 5_000
    end)

    Enum.each(workers, &send(&1.pid, :dispatch))
    Enum.each(workers, fn task -> assert {:ok, _count} = Task.await(task, 10_000) end)

    Sandbox.unboxed_run(Repo, fn ->
      assert length(jobs(event)) == 1
      refute Repo.get!(Event, event.id).wakeup_pending
    end)
  end

  defp assert_receive_job(event, deadline) do
    if jobs(event) == [] do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(20)
      assert_receive_job(event, deadline)
    end
  end

  defp prioritize(events) do
    ids = Enum.map(events, & &1.id)

    Repo.update_all(from(e in Event, where: e.id in ^ids),
      set: [available_at: ~U[1970-01-01 00:00:00Z]]
    )
  end

  defp attrs do
    operation_ref = Ecto.UUID.generate()

    %{
      event: "article.updated",
      worker: CMSOutboxArticle,
      operation_ref: operation_ref,
      dedupe_key: DedupeKey.encode([operation_ref, "article.updated"]),
      resource_type: "article",
      resource_id: Ecto.UUID.generate(),
      data: data(1),
      defer_wakeup: true
    }
  end

  defp data(actor_id) do
    %{
      community: "test",
      community_id: 2,
      thread: :post,
      inner_id: actor_id,
      article_id: Ecto.UUID.generate(),
      snapshot_id: Ecto.UUID.generate()
    }
  end

  defp jobs_query(event), do: from(job in Oban.Job, where: job.args["event_id"] == ^event.id)
  defp jobs(event), do: Repo.all(jobs_query(event))
end
