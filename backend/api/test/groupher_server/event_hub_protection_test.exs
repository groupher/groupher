defmodule GroupherServer.EventHubProtectionTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Batch, Model, Progress, Query, Recovery, Registry, Retention, WorkItems}

  defmodule Facts do
    use GroupherServer.EventHub

    event(:changed,
      required: [:article, :revision, :snapshot],
      identity: [:article, :revision],
      compare: [:snapshot],
      retention: :managed,
      validator: :valid?
    )

    def valid?(data) do
      is_binary(data.article) and is_integer(data.revision) and is_binary(data.snapshot)
    end
  end

  defmodule OtherFacts do
    use GroupherServer.EventHub

    event(:other,
      required: [:article, :revision, :snapshot],
      identity: [:article, :revision],
      compare: [:snapshot],
      validator: :valid?
    )

    def valid?(data), do: Facts.valid?(data)
  end

  defmodule Notices do
    use GroupherServer.EventHub, key: :notices
    listen([:changed])

    @impl true
    def work_keys(event), do: [{:scope, {:article, [event.payload.article]}}]
    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  defmodule Search do
    use GroupherServer.EventHub, key: :search
    listen([:changed])
    @impl true
    def merge_key(event), do: {:article, [event.payload.article]}
    @impl true
    def handle_batch(inputs) do
      {:ok, Enum.map(inputs, &%{claim: &1.claim, result: {:ok, {:covered, &1.claim.requested}}})}
    end
  end

  defmodule Owner do
    def authorize(_, %{actor_ref: "user/12", actor_type: :platform}, _), do: {:ok, :authorized}
    def authorize(_, _, _), do: {:error, :unauthorized}

    def recoverable(_, %{last_error_code: "superseded"}), do: {:error, :superseded}
    def recoverable(_, %{last_error_code: "expired_target"}), do: {:error, :expired_target}
    def recoverable(_, _), do: {:ok, :current}

    def admit(_, _, _) do
      if(Process.get(:expired), do: {:error, :expired_fact}, else: {:ok, :current})
    end

    def retention(_), do: if(Process.get(:expired), do: {:ok, :expired}, else: {:ok, :retain})

    def dependency(_, _, _) do
      if(Process.get(:independent), do: {:ok, :independent}, else: {:ok, :covered})
    end
  end

  setup do
    :ok = Sandbox.checkout(Repo)
    previous = Application.fetch_env(:groupher_server, :event_hub_test_owner)
    Application.put_env(:groupher_server, :event_hub_test_owner, Owner)

    on_exit(fn ->
      case previous do
        {:ok, owner} -> Application.put_env(:groupher_server, :event_hub_test_owner, owner)
        :error -> Application.delete_env(:groupher_server, :event_hub_test_owner)
      end
    end)

    registry =
      Registry.assemble!([Facts, Notices, Search], [notices: :runner, search: :runner], [], [], %{
        instance: "test",
        build: "protected"
      })

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: ~U[2026-01-01 23:59:59Z]
    }

    %{registry: registry, meta: meta, article: Ecto.UUID.generate()}
  end

  defp publish(context, revision) do
    data = %{article: context.article, revision: revision, snapshot: "private-fixture"}

    Repo.transact_result(fn ->
      EventHub.persist(context.registry, :changed, 1, data, context.meta)
    end)
  end

  defp dispatch(context, revision) do
    {:ok, event} = publish(context, revision)
    {:ok, _} = Batch.dispatch(context.registry, 1)
    Repo.get!(Model.Event, event.id)
  end

  defp request(row, type) do
    %{
      work_type: type,
      work_id: row.id,
      failure_generation: row.failure_generation,
      operation_ref: Ecto.UUID.generate(),
      actor_type: :platform,
      actor_ref: "user/12",
      reason_code: "manual_retry"
    }
  end

  defp fail_item(context, reason) do
    event = dispatch(context, 1)
    item = Repo.get_by!(Model.WorkItem, event_id: event.id)
    {:ok, claimed} = WorkItems.claim(item.id)
    {:ok, failed} = WorkItems.fail(claimed.id, claimed.claim_generation, reason, :terminal)
    failed
  end

  defp start_oban do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
  end

  test "清除已过期的独立重建来源，拒绝原事实重提", context do
    source = dispatch(context, 1)
    actor = %{actor_type: :platform, actor_ref: "user/12"}
    assert {:ok, [{_, :retained}]} = Retention.clean(actor, [source.id])
    assert {:ok, _} = EventHub.consume(context.registry, :notices, 0, 1)
    Process.put(:expired, true)
    Process.put(:independent, true)
    assert {:ok, [{_, :removed}]} = Retention.clean(actor, [source.id])
    refute Repo.get(Model.Event, source.id)
    assert {:ok, %{state: :retired}} = Query.inspect_event(actor, source.id)

    assert {:error, :unauthorized} =
             Query.inspect_event(%{actor | actor_ref: "user/13"}, source.id)

    assert %{event_type: "changed", key_digest: digest} = Repo.get!(Model.Retirement, source.id)
    assert digest == :crypto.hash(:sha256, source.business_key)
    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id == ^source.id))
    assert {:error, :expired_fact} = publish(context, 1)
    Application.delete_env(:groupher_server, :event_hub_test_owner)
    assert {:error, :expired_fact} = publish(context, 1)
    assert {:error, :retention_authority_unavailable} = publish(context, 2)
    ordinary = put_in(context.registry.events.changed.persistence.retention, :retain).registry
    assert {:error, :expired_fact} = publish(%{context | registry: ordinary}, 1)
    assert {:ok, _} = publish(%{context | registry: ordinary}, 2)

    other =
      Registry.assemble!([OtherFacts], [], [other: "fixture"], [], %{
        instance: "test",
        build: "other"
      })

    data = %{article: context.article, revision: 1, snapshot: "private-fixture"}

    assert {:ok, _} =
             Repo.transact_result(fn ->
               EventHub.persist(other, :other, 1, data, context.meta)
             end)

    assert {:ok, [%{applied: 1}]} = EventHub.consume(context.registry, :search, 0, 1)
  end

  test "清理未提交时重提阻塞在唯一键，提交后即使调用方忽略结果也无法复活", context do
    actor = %{actor_type: :platform, actor_ref: "user/12"}
    parent = self()

    source =
      Sandbox.unboxed_run(Repo, fn ->
        source = dispatch(context, 1)
        assert {:ok, _} = EventHub.consume(context.registry, :notices, 0, 1)
        assert {:ok, _} = EventHub.consume(context.registry, :search, 0, 1)
        source
      end)

    on_exit(fn ->
      cleanup_race(context)

      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from(r in Model.Retirement, where: r.event_id == ^source.id))
      end)
    end)

    cleaner =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Process.put(:expired, true)

          Repo.transact_result(fn ->
            assert {:ok, [{_, :removed}]} = Retention.clean(actor, [source.id])
            send(parent, :deleted)

            receive do
              :commit -> {:ok, :committed}
            after
              5_000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive :deleted, 3_000

    writer =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            pid =
              Repo.one!(
                from(e in Model.Event,
                  where: e.id == ^source.id,
                  select: fragment("pg_backend_pid()")
                )
              )

            send(parent, {:publishing, pid})
            data = %{article: context.article, revision: 1, snapshot: "private-fixture"}
            EventHub.persist(context.registry, :changed, 1, data, context.meta)
            {:ok, :ignored}
          end)
        end)
      end)

    assert_receive {:publishing, pid}, 3_000

    Sandbox.unboxed_run(Repo, fn ->
      wait_for_lock(pid, System.monotonic_time(:millisecond) + 2_000)
    end)

    send(cleaner.pid, :commit)
    assert {:ok, :committed} = Task.await(cleaner)
    assert {:error, :expired_fact} = Task.await(writer)

    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.get!(Model.Retirement, source.id)

      refute Repo.exists?(
               from(e in Model.Event,
                 where: e.type == ^source.type and e.business_key == ^source.business_key
               )
             )
    end)
  end

  defp wait_for_lock(pid, deadline) do
    unless Repo.exists?(
             from(a in "pg_stat_activity", where: a.pid == ^pid and a.wait_event_type == "Lock")
           ) do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(10)
      wait_for_lock(pid, deadline)
    end
  end

  test "依赖原事实时须等目标追平，保留未知及失败凭据", context do
    source = dispatch(context, 1)
    actor = %{actor_type: :platform, actor_ref: "user/12"}
    assert {:ok, _} = EventHub.consume(context.registry, :notices, 0, 1)
    Process.put(:expired, true)
    assert {:ok, [{_, :retained}]} = Retention.clean(actor, [source.id])
    assert {:ok, _} = EventHub.consume(context.registry, :search, 0, 1)
    assert {:ok, [{_, :removed}]} = Retention.clean(actor, [source.id])
    assert {:ok, [{_, :unknown}]} = Retention.clean(actor, [source.id])
  end

  test "未到期的服务端等待和历史审计阻止提前重投或清理", context do
    start_oban()
    failed = fail_item(context, :rate_limited)
    due = DateTime.add(DateTime.utc_now(:second), 600)
    Repo.update!(Ecto.Changeset.change(failed, available_at: due))
    req = request(failed, :work_item)
    assert {:error, :not_due} = Recovery.retry(req)
    assert Repo.get!(Model.WorkItem, failed.id).available_at == due

    Repo.update!(
      Ecto.Changeset.change(failed, available_at: ~U[2026-01-01 00:00:00Z])
    )

    assert {:ok, %{outcome: :requeued}} = Recovery.retry(req)
    assert {:ok, _} = EventHub.consume(context.registry, :notices, 0, 1)
    assert {:ok, _} = EventHub.consume(context.registry, :search, 0, 1)
    Process.put(:expired, true)

    assert {:ok, [{_, :retained}]} =
             Retention.clean(%{actor_type: :platform, actor_ref: "user/12"}, [failed.event_id])

    assert Repo.get!(Model.Event, failed.event_id).dispatch_status == :dispatched
  end

  test "唤醒登记失败撤销重置和审计", context do
    failed = fail_item(context, :exhausted)
    request = request(failed, :work_item)
    assert {:error, :wakeup_unavailable} = Recovery.retry(request)
    assert Repo.get!(Model.WorkItem, failed.id).status == :failed
    refute Repo.exists?(from(r in Model.Recovery, where: r.work_id == ^failed.id))
  end

  test "来源检查按历史凭据核对覆盖，不从新装配推定成功", context do
    actor = %{actor_type: :platform, actor_ref: "user/12"}
    first = dispatch(context, 1)
    second = dispatch(context, 2)
    assert {:ok, [claim]} = Progress.claim_batch("search", 1)
    assert {:ok, _} = Progress.confirm(claim.id, claim.claim_generation, 1)
    assert {:ok, old} = Query.inspect_event(actor, first.id)
    assert {:ok, new} = Query.inspect_event(actor, second.id)
    assert %{generation: 1, covered: true} = old.listeners["search"]
    assert %{generation: 2, covered: false} = new.listeners["search"]
    assert [%{state: :pending}] = old.listeners["notices"].items
    refute inspect(old) =~ "private-fixture"
    refute inspect(new) =~ context.article
    assert {:ok, %{state: :unknown}} = Query.inspect_event(actor, Ecto.UUID.generate())
  end

  test "只读查询区分租约、隔离和截断，不返回事实正文", context do
    actor = %{actor_type: :platform, actor_ref: "user/12"}
    first = fail_item(context, :external_unknown)
    second = dispatch(context, 2)
    item = Repo.get_by!(Model.WorkItem, event_id: second.id)
    assert {:ok, claim} = WorkItems.claim(item.id)
    assert {:ok, report} = Query.status(actor, listener: "notices", failed: true)
    assert [%{state: :failed, id: id}] = report.work_items.rows
    assert id == first.id
    assert report.events.rows == []
    assert report.progress.rows == []
    refute inspect(report) =~ "private-fixture"
    assert {:ok, %{work_items: %{truncated: true}}} = Query.status(actor, limit: 1)
    assert {:ok, all} = Query.status(actor, listener: "notices")
    assert Enum.any?(all.work_items.rows, &(&1.state == :active and &1.id == claim.id))
    assert {:error, :unauthorized} = Query.status(%{actor | actor_ref: "user/13"}, [])
    assert {:error, :invalid_filter} = Query.status(actor, limit: 101)
    assert Repo.get!(Model.WorkItem, claim.id).claim_generation == claim.claim_generation
  end

  test "无装配默认拒绝，过期目标、替代目标和外部未知结果均不重发", context do
    failed = fail_item(context, :external_unknown)
    req = request(failed, :work_item)
    assert {:error, :frozen} = Recovery.retry(req)
    assert {:error, :unauthorized} = Recovery.retry(%{req | actor_ref: "user/13"})

    for {code, reason} <- [{"expired_target", :expired_target}, {"superseded", :superseded}] do
      Repo.update!(Ecto.Changeset.change(failed, last_error_code: code))
      assert {:error, ^reason} = Recovery.retry(req)
    end

    Application.delete_env(:groupher_server, :event_hub_test_owner)
    assert {:error, :unauthorized} = Recovery.retry(req)
    refute Repo.exists?(from(r in Model.Recovery, where: r.work_id == ^failed.id))
    assert Repo.get!(Model.WorkItem, failed.id).status == :failed
  end

  test "范围接收与分页中断后按提交检查点继续，旧领取不能再推进", context do
    on_exit(fn -> cleanup_race(context) end)
    source = Sandbox.unboxed_run(Repo, fn -> dispatch(context, 1) end)
    item = Sandbox.unboxed_run(Repo, fn -> Repo.get_by!(Model.WorkItem, event_id: source.id) end)
    key = source.id

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, claim} = WorkItems.claim(item.id)

      assert {:error, :interrupted} =
               Repo.transact_result(fn ->
                 assert {:ok, _} =
                          Progress.request("fixture_scan", key, DateTime.utc_now(:second))

                 assert {:ok, _} = WorkItems.confirm(claim.id, claim.claim_generation)
                 {:error, :interrupted}
               end)

      refute Repo.exists?(from(p in Model.Progress, where: p.target_key == ^key))
      assert Repo.get!(Model.WorkItem, item.id).status == :claimed

      Repo.update!(
        Ecto.Changeset.change(claim, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
      )

      assert {:ok, replacement} = WorkItems.claim(item.id)
      assert {:error, :stale_claim} = WorkItems.confirm(claim.id, claim.claim_generation)

      assert {:ok, _} =
               Repo.transact_result(fn ->
                 assert {:ok, _} =
                          Progress.request("fixture_scan", key, DateTime.utc_now(:second))

                 WorkItems.confirm(replacement.id, replacement.claim_generation)
               end)

      assert {:ok, []} = WorkItems.claim_batch("notices", 0, 1)
      assert {:ok, _} = Progress.request("fixture_scan", key, DateTime.utc_now(:second))

      assert {:ok, page} =
               Progress.claim(
                 Repo.get_by!(Model.Progress, listener_key: "fixture_scan", target_key: key).id
               )

      assert {:ok, _} = finish_page(page, 1)
    end)

    parent = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          {:ok, [claim]} = Progress.claim_batch("fixture_scan", 1)

          Repo.transact_result(fn ->
            {:ok, _} = finish_page(claim, 2)
            send(parent, {:written, claim})

            receive do
              :resume -> {:ok, :written}
            after
              5_000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive {:written, claim}, 3_000
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :killed}, 3_000

    Sandbox.unboxed_run(Repo, fn ->
      cursor = Repo.one!(from(p in Model.Progress, where: p.id == ^claim.id, lock: "FOR UPDATE"))
      assert cursor.applied == 1

      assert Repo.get_by!(Model.Progress, listener_key: "fixture_page", target_key: key).requested ==
               1

      Repo.update!(
        Ecto.Changeset.change(cursor, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
      )

      assert {:ok, [next]} = Progress.claim_batch("fixture_scan", 1)
      assert {:error, :stale_claim} = Progress.confirm(claim.id, claim.claim_generation, 2)
      assert {:ok, %{applied: 2}} = finish_page(next, 2)

      assert Repo.get_by!(Model.Progress, listener_key: "fixture_page", target_key: key).requested ==
               2

      assert {:ok, []} = Progress.claim_batch("fixture_scan", 1)
      assert {:ok, []} = WorkItems.claim_batch("notices", 0, 1)
    end)
  end

  defp finish_page(claim, generation) do
    Repo.transact_result(fn ->
      with {:ok, _} <-
             Progress.request("fixture_page", claim.target_key, DateTime.utc_now(:second)) do
        Progress.confirm(claim.id, claim.claim_generation, generation)
      end
    end)
  end

  test "双 Worker 同代次重投只产生一张凭据和一次唤醒", context do
    start_oban()
    on_exit(fn -> cleanup_race(context) end)
    failed = Sandbox.unboxed_run(Repo, fn -> fail_item(context, :exhausted) end)
    request = request(failed, :work_item)
    parent = self()

    tasks =
      for _ <- 1..2 do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> Recovery.retry(request)
            after
              5_000 -> {:error, :timeout}
            end
          end)
        end)
      end

    for _ <- tasks do
      assert_receive {:ready, pid}, 5_000
      send(pid, :go)
    end

    replies = Task.await_many(tasks)

    assert Enum.sort(Enum.map(replies, fn {:ok, result} -> result.outcome end)) ==
             [:already_recovered, :requeued]

    assert length(Enum.uniq(Enum.map(replies, fn {:ok, result} -> result.receipt_id end))) == 1

    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.aggregate(from(r in Model.Recovery, where: r.work_id == ^failed.id), :count) ==
               1

      assert Repo.aggregate(
               from(j in Oban.Job,
                 where:
                   j.worker == "GroupherServer.Jobs.EventHubWake" and
                     j.args["operation_ref"] == ^request.operation_ref
               ),
               :count
             ) == 1

      assert {:ok, [%{status: :completed}]} = EventHub.consume(context.registry, :notices, 0, 1)
      assert {:ok, []} = EventHub.consume(context.registry, :notices, 0, 1)
      assert {:ok, [%{applied: 1}]} = EventHub.consume(context.registry, :search, 0, 1)
    end)
  end

  defp cleanup_race(context) do
    Sandbox.unboxed_run(Repo, fn ->
      events = from(e in Model.Event, where: e.operation_ref == ^context.meta.operation_ref)
      ids = Repo.all(from(e in events, select: e.id))
      items = from(w in Model.WorkItem, where: w.event_id in ^ids)
      work_ids = Repo.all(from(w in items, select: w.id))
      receipts = from(r in Model.Recovery, where: r.work_id in ^work_ids)
      keys = [Jason.encode!([:target, :article, [context.article]])]
      operations = Repo.all(from(r in receipts, select: r.operation_ref))

      Repo.delete_all(
        from(j in Oban.Job,
          where:
            j.worker == "GroupherServer.Jobs.EventHubWake" and
              j.args["operation_ref"] in ^operations
        )
      )

      Repo.delete_all(receipts)
      Repo.delete_all(items)

      Repo.delete_all(
        from(p in Model.Progress, where: p.target_key in ^keys and p.listener_key == "search")
      )

      Repo.delete_all(
        from(p in Model.Progress,
          where: p.listener_key in ["fixture_scan", "fixture_page"] and p.target_key in ^ids
        )
      )

      Repo.delete_all(events)
    end)
  end

  test "恢复与审计及唤醒同事务，重放必须重新授权", context do
    start_oban()
    failed = fail_item(context, :exhausted)
    req = request(failed, :work_item)
    assert {:ok, %{outcome: :requeued, receipt_id: receipt}} = Recovery.retry(req)
    assert {:ok, %{outcome: :already_recovered, receipt_id: ^receipt}} = Recovery.retry(req)
    assert {:error, :unauthorized} = Recovery.retry(%{req | actor_ref: "user/13"})
    assert {:error, :operation_conflict} = Recovery.retry(%{req | reason_code: "another_reason"})

    assert {:error, :generation_recovered} =
             Recovery.retry(%{req | operation_ref: Ecto.UUID.generate()})

    assert %{status: :pending, failure_generation: 1, attempts: 0, claim_generation: 1} =
             Repo.get!(Model.WorkItem, failed.id)

    assert %{previous_error_code: "exhausted", previous_claim_generation: 1} =
             Repo.get!(Model.Recovery, receipt)

    assert Repo.aggregate(from(r in Model.Recovery, where: r.work_id == ^failed.id), :count) == 1

    assert Repo.aggregate(
             from(j in Oban.Job, where: j.worker == "GroupherServer.Jobs.EventHubWake"),
             :count
           ) == 1

    assert {:error, :stale_claim} = WorkItems.confirm(failed.id, failed.claim_generation)
    assert {:ok, [completed]} = EventHub.consume(context.registry, :notices, 0, 1)
    assert completed.claim_generation == 2
  end

  test "来源失败只恢复未交接源，进度失败重投保留最早等待", context do
    start_oban()
    {:ok, event} = publish(context, 1)

    altered =
      Registry.assemble!([Facts, Notices], [notices: :runner], [], [], %{
        instance: "test",
        build: "altered"
      })

    assert {:error, :invalid_route} = EventHub.handoff(altered, event.id, %{})
    failed = Repo.get!(Model.Event, event.id)
    assert {:ok, %{outcome: :requeued}} = Recovery.retry(request(failed, :event))
    assert {:ok, _} = Batch.dispatch(context.registry, 1)

    [target] =
      Repo.all(
        from(p in Model.Progress,
          where: p.target_key == ^Jason.encode!([:target, :article, [context.article]])
        )
      )

    assert {:ok, claim} = Progress.claim(target.id)
    assert {:ok, failed} = Progress.fail(target.id, claim.claim_generation, :exhausted, :terminal)
    assert {:ok, %{outcome: :requeued}} = Recovery.retry(request(failed, :progress))
    current = Repo.get!(Model.Progress, target.id)
    assert current.oldest_pending_at == target.oldest_pending_at
    assert current.requested == 1 and current.applied == 0
    assert {:ok, [%{applied: 1}]} = EventHub.consume(context.registry, :search, 0, 1)
    assert Repo.get!(Model.Event, event.id).attempts == 1
  end
end
