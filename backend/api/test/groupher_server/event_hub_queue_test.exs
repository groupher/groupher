defmodule GroupherServer.EventHubQueueTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Jobs, Performance, Repo}
  alias EventHub.{Batch, Lease, Model, Progress, Registry, Runner, WorkItems}
  alias Performance.SqlCapture

  defmodule Facts do
    use GroupherServer.EventHub

    event(:published,
      required: [:article, :binding, :revision],
      identity: [:article, :binding, :revision],
      compare: [],
      validator: :valid?
    )

    def valid?(payload) do
      is_binary(payload.article) and is_integer(payload.binding) and is_integer(payload.revision)
    end
  end

  defmodule Search do
    use GroupherServer.EventHub, key: :search
    listen([:published])

    @impl true
    def merge_key(event), do: {:article, [event.payload.article, event.payload.binding]}

    @impl true
    def handle_batch(inputs) do
      {:ok,
       Enum.map(inputs, fn input ->
         %{claim: input.claim, result: {:ok, {:covered, input.claim.requested}}}
       end)}
    end
  end

  defmodule Notices do
    use GroupherServer.EventHub, key: :notices
    listen([:published])

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  defmodule Grouped do
    use GroupherServer.EventHub, key: :notices
    listen([:published])

    @impl true
    def handle_batch(inputs) do
      reports =
        Enum.map(inputs, fn input ->
          result =
            case input.event.payload.revision do
              98 -> {:error, {:retry, :busy}}
              99 -> {:error, {:retry, :busy}}
              100 -> {:error, {:failed, :invalid}}
              _ -> {:ok, :completed}
            end

          %{claim: input.claim, result: result}
        end)

      [first | _] = reports

      case hd(inputs).event.payload.binding do
        2 ->
          {:ok, tl(reports)}

        3 ->
          {:ok, List.replace_at(reports, 1, first)}

        4 ->
          {:ok, [%{first | claim: %{first.claim | identity: Ecto.UUID.generate()}} | tl(reports)]}

        5 ->
          {:ok, [%{first | claim: %{first.claim | generation: 0}} | tl(reports)]}

        6 ->
          {:ok, _} = Progress.request("fixture", hd(inputs).event.id, DateTime.utc_now(:second))
          {:error, {:retry, :busy}}

        7 ->
          {:ok, _} = Progress.request("fixture", hd(inputs).event.id, DateTime.utc_now(:second))

          Repo.update_all(from(w in Model.WorkItem, where: w.id == ^first.claim.identity),
            set: [lease_until: DateTime.add(DateTime.utc_now(:second), -1)]
          )

          {:ok, reports}

        8 ->
          {:error, {:retry, :"bad\n"}}

        _ ->
          {:ok, Enum.reverse(reports)}
      end
    end
  end

  defp registry(listeners) do
    execution = Enum.map(listeners, &{&1.__event_hub__().listener.key, :runner})
    unused = if listeners == [], do: [published: "fixture"], else: []

    Registry.assemble!([Facts | listeners], execution, unused, [], %{
      build: "test",
      instance: "test"
    })
  end

  setup do
    :ok = Sandbox.checkout(Repo)

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: ~U[2026-01-01 12:00:00Z]
    }

    payload = %{article: Ecto.UUID.generate(), binding: 1, revision: 1}
    %{registry: registry([Notices, Search]), payload: payload, meta: meta}
  end

  defp publish(context, attributes) do
    data = Map.merge(context.payload, attributes)

    {:ok, event} =
      Repo.transact_result(fn ->
        EventHub.persist(context.registry, :published, 1, data, context.meta)
      end)

    event.id
  end

  defp progress(context, binding) do
    target = Jason.encode!([:target, :article, [context.payload.article, binding]])
    Repo.get_by(Model.Progress, listener_key: "search", target_key: target)
  end

  test "逐项限额按分区隔离，过期重领后旧代次不能确认或补记失败", context do
    ids = for revision <- 1..4, do: publish(context, %{revision: revision})
    assert {:ok, _} = Batch.dispatch(context.registry, 4)
    other = Repo.get_by!(Model.WorkItem, event_id: hd(ids))
    Repo.update!(Ecto.Changeset.change(other, partition: 1))
    assert {:ok, [one, two]} = WorkItems.claim_batch("notices", 0, 2)

    assert [{one.available_at, one.id}, {two.available_at, two.id}] ==
             Enum.sort([{one.available_at, one.id}, {two.available_at, two.id}])

    assert {:ok, [three]} = WorkItems.claim_batch("notices", 0, 2)
    assert three.id not in [one.id, two.id]
    assert {:ok, []} = WorkItems.claim_batch("notices", 0, 2)
    assert {:ok, [part]} = WorkItems.claim_batch("notices", 1, 2)
    assert part.id == other.id
    expired = DateTime.add(DateTime.utc_now(:second), -1)
    Repo.update!(Ecto.Changeset.change(one, lease_until: expired))
    assert {:ok, [next]} = WorkItems.claim_batch("notices", 0, 2)
    assert next.claim_generation == one.claim_generation + 1
    assert {:ok, _} = WorkItems.confirm(next.id, next.claim_generation)
    assert {:error, :stale_claim} = WorkItems.fail(one.id, one.claim_generation, :late, :terminal)
    assert %{status: :completed, failure_generation: 0} = Repo.get!(Model.WorkItem, one.id)
  end

  test "热点目标只占一个席位，部分推进与退避保留最早等待", context do
    for revision <- 1..10, do: publish(context, %{revision: revision})
    publish(context, %{binding: 2})
    assert {:ok, _} = Batch.dispatch(context.registry, 11)
    assert {:ok, claims} = Progress.claim_batch("search", 2)
    assert length(claims) == 2
    hot = Enum.find(claims, &(&1.captured_requested == 10))
    cold = Enum.find(claims, &(&1.captured_requested == 1))
    assert {:ok, _} = Progress.confirm(cold.id, cold.claim_generation, 1)
    for revision <- 11..12, do: publish(context, %{revision: revision})
    assert {:ok, _} = Batch.dispatch(context.registry, 2)
    assert {:error, :stale_claim} = Progress.confirm(hot.id, hot.claim_generation, 12)
    assert {:ok, partial} = Progress.confirm(hot.id, hot.claim_generation, 10)
    assert partial.oldest_pending_at == hot.oldest_pending_at
    assert {:ok, [next]} = Progress.claim_batch("search", 2)
    assert next.captured_requested == 12
    assert {:ok, delayed} = Progress.fail(next.id, next.claim_generation, :busy, 30)
    assert {:ok, []} = Progress.claim_batch("search", 2)
    assert delayed.oldest_pending_at == hot.oldest_pending_at
    assert progress(context, 2).applied == 1
  end

  test "双 Worker 同时领取，成功后旧失败补记不能覆盖", context do
    on_exit(fn -> cleanup(context) end)
    parent = self()

    ids =
      Sandbox.unboxed_run(Repo, fn ->
        ids = for revision <- 1..4, do: publish(context, %{revision: revision})
        assert {:ok, _} = Batch.dispatch(context.registry, 4)
        ids
      end)

    workers =
      for _ <- 1..2 do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> WorkItems.claim_batch("notices", 0, 2)
            after
              5_000 -> {:error, :timeout}
            end
          end)
        end)
      end

    for _ <- workers do
      assert_receive {:ready, pid}, 5_000
      send(pid, :go)
    end

    assert [{:ok, first}, {:ok, second}] = Task.await_many(workers)
    assert length(first) == 2 and length(second) == 2
    claims = first ++ second
    assert Enum.sort(Enum.map(claims, & &1.event_id)) == Enum.sort(ids)
    claim = hd(first)

    Sandbox.unboxed_run(Repo, fn ->
      assert {:error, :abort} =
               Repo.transact_result(fn ->
                 assert {:ok, _} = WorkItems.confirm(claim.id, claim.claim_generation)
                 {:error, :abort}
               end)
    end)

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, _} = WorkItems.confirm(claim.id, claim.claim_generation)
    end)

    Sandbox.unboxed_run(Repo, fn ->
      assert {:error, :stale_claim} =
               WorkItems.fail(claim.id, claim.claim_generation, :late, :terminal)

      assert %{status: :completed, failure_generation: 0} = Repo.get!(Model.WorkItem, claim.id)
    end)
  end

  defp cleanup(context) do
    Sandbox.unboxed_run(Repo, fn ->
      events = from(e in Model.Event, where: e.operation_ref == ^context.meta.operation_ref)
      ids = Repo.all(from(e in events, select: e.id))
      Repo.delete_all(from(w in Model.WorkItem, where: w.event_id in ^ids))
      Repo.delete_all(events)

      Repo.delete_all(
        from(p in Model.Progress, where: p.listener_key == "fixture" and p.target_key in ^ids)
      )

      Repo.delete!(progress(context, 1))
    end)
  end

  test "批量回调按完整领取身份处理 97 成功、2 延期和 1 隔离", context do
    context = %{context | registry: registry([Grouped])}
    for revision <- 1..100, do: publish(context, %{revision: revision})
    assert {:ok, %{dispatched: ids}} = Batch.dispatch(context.registry, 100)
    job = %Oban.Job{args: %{"listener" => "notices", "partition" => 0}}

    {result, sample} =
      SqlCapture.capture(Ecto.UUID.generate(), "event-hub.job", fn ->
        Jobs.EventHubConsume.consume(context.registry, job)
      end)

    assert {:ok, 100} = result
    assert sample.status == "collected"
    assert SqlCapture.counts(sample.queries)["sql-count"] == 7
    rows = Repo.all(from(w in Model.WorkItem, where: w.event_id in ^ids))
    assert Enum.frequencies_by(rows, & &1.status) == %{completed: 97, pending: 2, failed: 1}
    assert {:ok, []} = WorkItems.claim_batch("notices", 0, 100)
    delayed = for w <- rows, w.status == :pending, do: w.id

    Repo.update_all(from(w in Model.WorkItem, where: w.id in ^delayed),
      set: [available_at: DateTime.utc_now(:second)]
    )

    assert {:ok, retried} = WorkItems.claim_batch("notices", 0, 100)
    assert Enum.sort(Enum.map(retried, & &1.id)) == Enum.sort(delayed)
    assert Enum.all?(retried, &(&1.claim_generation == 2))
    assert {:error, :stale_claim} = Runner.run(context.registry, :notices, rows)
  end

  test "漏报、重复、外来及错误代次全组回滚", context do
    context = %{context | registry: registry([Grouped])}

    for binding <- 2..5 do
      for revision <- 1..2, do: publish(context, %{binding: binding, revision: revision})
      assert {:ok, _} = Batch.dispatch(context.registry, 2)
      assert {:ok, claims} = WorkItems.claim_batch("notices", 0, 2)
      assert {:error, :invalid_report} = Runner.run(context.registry, :notices, claims)

      for row <- claims do
        assert Repo.get!(Model.WorkItem, row.id).status == :claimed
      end
    end
  end

  test "整批失败独立记账，单项回调与目标覆盖分别确认", context do
    batch = %{context | registry: registry([Grouped])}
    id = publish(batch, %{binding: 6})
    assert {:ok, _} = Batch.dispatch(batch.registry, 1)
    assert {:ok, claims} = WorkItems.claim_batch("notices", 0, 1)

    assert {:ok, [%{status: :pending, last_error_code: "busy"}]} =
             Runner.run(batch.registry, :notices, claims)

    refute Repo.exists?(from(p in Model.Progress, where: p.target_key == ^id))

    publish(context, %{binding: 1})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)
    assert {:ok, items} = WorkItems.claim_batch("notices", 0, 1)
    assert {:ok, [%{status: :completed}]} = Runner.run(context.registry, :notices, items)
    assert {:ok, targets} = Progress.claim_batch("search", 1)

    assert {:ok, [%{applied: 1, oldest_pending_at: nil}]} =
             Runner.run(context.registry, :search, targets)
  end

  test "执行中到期回滚业务写入，处置无效时 Job 返回错误", context do
    context = %{context | registry: registry([Grouped])}
    id = publish(context, %{binding: 7})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)
    job = %Oban.Job{args: %{"listener" => "notices", "partition" => 0}}
    assert {:error, :stale_claim} = Jobs.EventHubConsume.consume(context.registry, job)
    refute Repo.exists?(from(p in Model.Progress, where: p.target_key == ^id))
    assert %{status: :claimed, failure_generation: 0} = Repo.get_by!(Model.WorkItem, event_id: id)
    bad = publish(context, %{binding: 8})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)
    assert {:error, :invalid_failure} = Jobs.EventHubConsume.consume(context.registry, job)

    assert %{status: :claimed, failure_generation: 0} =
             Repo.get_by!(Model.WorkItem, event_id: bad)
  end

  defmodule Slow do
    use GroupherServer.EventHub, key: :slow, isolated: true
    listen([:published])

    @impl true
    def handle_batch(inputs) do
      if owner = Process.get(:slow_owner) do
        {:ok, _} = Progress.request("fixture", hd(inputs).event.id, DateTime.utc_now(:second))
        send(owner, :inside)

        receive do
          :release -> :ok
        after
          5_000 -> raise "fixture timeout"
        end
      end

      {:ok, Enum.map(inputs, &%{claim: &1.claim, result: {:ok, :completed}})}
    end
  end

  defp grouped(listeners) do
    execution = Enum.map(listeners, &{&1.__event_hub__().listener.key, :grouped})

    Registry.assemble!([Facts | listeners], execution, [], [], %{
      instance: "test",
      build: "grouped"
    })
  end

  test "短事务组单次锁定、读取来源和确认，回滚后补记拒绝已完成代次", context do
    context = %{context | registry: grouped([Grouped])}
    ids = for revision <- 1..10, do: publish(context, %{revision: revision})
    assert {:ok, _} = Batch.dispatch(context.registry, 10)

    assert {:error, {:rollback, original}} =
             Repo.transact_result(fn ->
               assert {:ok, rows} = WorkItems.lock_group("notices", 0, 10)
               {:error, {:rollback, rows}}
             end)

    {result, sample} =
      SqlCapture.capture(Ecto.UUID.generate(), "event-hub.grouped", fn ->
        EventHub.consume(context.registry, :notices, 0, 10)
      end)

    assert {:ok, rows} = result
    assert Enum.sort(Enum.map(rows, & &1.event_id)) == Enum.sort(ids)
    assert Enum.all?(rows, &(&1.status == :completed and &1.claim_generation == 1))
    assert sample.status == "collected"
    assert SqlCapture.counts(sample.queries)["sql-count"] == 3
    assert {:error, :stale_claim} = Repo.transact_result(fn -> Lease.recheck_group(original) end)

    assert Repo.aggregate(
             from(w in Model.WorkItem, where: w.event_id in ^ids and w.status == :completed),
             :count
           ) == 10
  end

  test "同组短事务提交后，后一组回滚不会重做已完成工作", context do
    context = %{context | registry: grouped([Grouped])}
    first = publish(context, %{revision: 1})
    later = publish(context, %{binding: 6, revision: 2})
    assert {:ok, _} = Batch.dispatch(context.registry, 2)

    Repo.update_all(from(w in Model.WorkItem, where: w.event_id == ^first),
      set: [available_at: DateTime.add(DateTime.utc_now(:second), -60)]
    )

    assert {:ok, [%{status: :completed, event_id: ^first, claim_generation: 1}]} =
             EventHub.consume(context.registry, :notices, 0, 1)

    assert {:ok, [%{status: :pending, event_id: ^later, claim_generation: 1}]} =
             EventHub.consume(context.registry, :notices, 0, 1)

    refute Repo.exists?(from(p in Model.Progress, where: p.target_key == ^later))
    assert {:ok, []} = EventHub.consume(context.registry, :notices, 0, 1)
    assert %{status: :completed, attempts: 1} = Repo.get_by!(Model.WorkItem, event_id: first)
  end

  test "短事务合并目标只确认已锁快照，同一目标追加后保留欠账", context do
    context = %{context | registry: grouped([Search])}
    publish(context, %{revision: 1})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)

    assert {:ok, [%{applied: 1, claim_generation: 1, lease_until: nil}]} =
             EventHub.consume(context.registry, :search, 0, 1)

    publish(context, %{revision: 2})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)

    assert {:ok, [%{applied: 2, claim_generation: 2, lease_until: nil}]} =
             EventHub.consume(context.registry, :search, 0, 1)
  end

  test "热点部分推进后，持续欠账让出最早等待的冷目标", context do
    for revision <- 1..3, do: publish(context, %{revision: revision})
    publish(context, %{binding: 2})
    assert {:ok, _} = Batch.dispatch(context.registry, 4)
    hot = progress(context, 1)
    cold = progress(context, 2)
    now = DateTime.utc_now(:second)
    Repo.update!(Ecto.Changeset.change(hot, oldest_pending_at: DateTime.add(now, -100)))
    Repo.update!(Ecto.Changeset.change(cold, oldest_pending_at: DateTime.add(now, -30)))
    assert {:ok, [first]} = Progress.claim_batch("search", 1)
    assert first.id == hot.id
    assert {:ok, partial} = Progress.confirm(first.id, first.claim_generation, 1)
    assert partial.oldest_pending_at == first.oldest_pending_at
    assert {:ok, [second]} = Progress.claim_batch("search", 1)
    assert second.id == cold.id
  end

  test "空装配沿用原配置，激活的普通角色仅注册一次补扫和隔离队列" do
    options = Application.fetch_env!(:groupher_server, Oban)
    empty = Registry.assemble!([], [], [], [], %{instance: "test", build: "empty"})
    assert Jobs.event_hub_options(empty, options) == options
    registry = grouped([Slow, Search])
    configured = Jobs.event_hub_options(registry, options)
    assert configured[:queues][:event_hub_isolated] == 1
    assert Jobs.event_hub_options(registry, configured) == configured
    cron = configured[:plugins][Oban.Plugins.Cron][:crontab]
    assert Enum.count(cron, fn {_, worker} -> worker == Jobs.EventHubWake end) == 1
  end

  test "丢失唤醒后补扫只返回到期工作，跳过活跃租约与退避", context do
    for revision <- 1..3, do: publish(context, %{revision: revision})
    assert {:ok, _} = Batch.dispatch(context.registry, 3)
    assert {:ok, [active, delayed, expired]} = WorkItems.claim_batch("notices", 0, 3)
    assert {:ok, _} = WorkItems.fail(delayed.id, delayed.claim_generation, :busy, 600)
    assert {:ok, [target]} = Progress.claim_batch("search", 1)
    assert {:ok, _} = Progress.confirm(target.id, target.claim_generation, 3)
    assert {:ok, []} = EventHub.sweep(context.registry)

    Repo.update!(
      Ecto.Changeset.change(expired, lease_until: DateTime.add(DateTime.utc_now(:second), -1))
    )

    assert {:ok, [%{listener: "notices", partition: 0}]} = EventHub.sweep(context.registry)
    assert {:ok, [completed]} = EventHub.consume(context.registry, :notices, 0, 3)
    assert completed.id == expired.id
    assert completed.claim_generation == expired.claim_generation + 1
    assert {:error, :stale_claim} = WorkItems.confirm(expired.id, expired.claim_generation)
    assert Repo.get!(Model.WorkItem, active.id).status == :claimed
    assert {:ok, []} = EventHub.sweep(context.registry)
  end

  test "补扫登记实际 Oban 任务，不因重复提示重新登记", context do
    assert {:ok, :checked} = EventHub.Registry.check_declarations!([Slow], [Slow])

    assert_raise ArgumentError, ~r/non-test declaration/, fn ->
      EventHub.assemble_isolated!([Slow], [slow: :grouped], [], %{
        instance: "test",
        build: "queue"
      })
    end

    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    context = %{context | registry: grouped([Slow, Search])}
    consumers = from(j in Oban.Job, where: j.worker == "GroupherServer.Jobs.EventHubConsume")
    existing = Repo.all(from(j in consumers, select: j.id))
    ids = for revision <- 1..11, do: publish(context, %{revision: revision})
    assert {:ok, 2} = Jobs.EventHubWake.wake(context.registry)
    assert {:ok, 0} = Jobs.EventHubWake.wake(context.registry)

    assert Repo.aggregate(
             from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :dispatched),
             :count
           ) == 11

    jobs = Repo.all(from(j in consumers, where: j.id not in ^existing))

    assert Enum.sort(Enum.map(jobs, &{&1.args["listener"], &1.queue})) ==
             [{"search", "cms_outbox"}, {"slow", "event_hub_isolated"}]

    slow = Enum.find(jobs, &(&1.args["listener"] == "slow"))
    assert {:ok, 10} = Jobs.EventHubConsume.consume(context.registry, slow)

    assert Repo.aggregate(
             from(w in Model.WorkItem, where: w.event_id in ^ids and w.status == :pending),
             :count
           ) == 1

    assert {:ok, 1} = Jobs.EventHubConsume.consume(context.registry, slow)
    assert {:ok, 0} = Jobs.EventHubConsume.consume(context.registry, slow)
  end

  test "来源批次未尽只登记一个补扫后继，空扫不再续发", context do
    start_supervised!({Oban, repo: Repo, testing: :manual, queues: false, plugins: false})
    context = %{context | registry: registry([Notices])}
    ids = for revision <- 1..101, do: publish(context, %{revision: revision})
    assert {:ok, 1} = Jobs.EventHubWake.wake(context.registry)

    successor =
      Repo.get_by!(Oban.Job, worker: "GroupherServer.Jobs.EventHubWake", state: "available")

    assert Repo.aggregate(
             from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :pending),
             :count
           ) == 1

    assert {:ok, 0} = Jobs.EventHubWake.wake(context.registry)

    assert Repo.aggregate(
             from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :dispatched),
             :count
           ) == 101

    assert {:ok, {_, false}} = EventHub.sweep_batch(context.registry)
    assert Repo.get!(Oban.Job, successor.id).state == "available"

    assert {:ok, {[], false}} =
             EventHub.sweep_batch(
               Registry.assemble!([], [], [], [], %{instance: "test", build: "empty"})
             )
  end

  test "慢监听器持锁仍可让健康角色处理相同来源", context do
    context = %{context | registry: grouped([Slow, Search])}
    on_exit(fn -> cleanup(context) end)
    parent = self()

    id =
      Sandbox.unboxed_run(Repo, fn ->
        id = publish(context, %{revision: 1})
        assert {:ok, _} = Batch.dispatch(context.registry, 1)
        id
      end)

    task =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Process.put(:slow_owner, parent)
          EventHub.consume(context.registry, :slow, 0, 1)
        end)
      end)

    assert_receive :inside, 2_000

    result =
      Sandbox.unboxed_run(Repo, fn ->
        EventHub.consume(context.registry, :search, 0, 1)
      end)

    send(task.pid, :release)
    assert {:ok, [%{applied: 1}]} = result
    assert {:ok, [%{event_id: ^id, status: :completed}]} = Task.await(task)
  end

  test "执行信号只记录已提交组，关闭采集后仍可排空", context do
    key = :event_hub_signals
    previous = Application.fetch_env(:groupher_server, key)
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:groupher_server, :event_hub, :execute],
        &__MODULE__.record/4,
        self()
      )

    on_exit(fn ->
      :telemetry.detach(ref)

      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    Application.put_env(:groupher_server, key, true)
    context = %{context | registry: grouped([Grouped, Search])}
    publish(context, %{revision: 1})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)
    assert {:ok, _} = EventHub.consume(context.registry, :notices, 0, 1)
    assert_receive {:execute, %{completed: 1}, %{listener: :notices}}
    assert {:ok, []} = EventHub.consume(context.registry, :notices, 0, 1)
    assert {:ok, _} = EventHub.consume(context.registry, :search, 0, 1)
    assert_receive {:execute, %{advanced: 1, caught_up: 1}, %{listener: :search}}
    refute_received {:execute, _, _}
    Application.put_env(:groupher_server, key, false)
    publish(context, %{revision: 2})
    assert {:ok, _} = Batch.dispatch(context.registry, 1)
    assert {:ok, _} = EventHub.consume(context.registry, :notices, 0, 1)
    assert {:ok, _} = EventHub.consume(context.registry, :search, 0, 1)
    refute_received {:execute, _, _}
    assert progress(context, 1).applied == 2
  end

  def record(_, measurements, metadata, owner) do
    send(owner, {:execute, measurements, metadata})
  end

  test "短事务进程退出撤销临时业务写入，停写后可重扫", context do
    context = %{context | registry: grouped([Slow, Search])}
    on_exit(fn -> cleanup(context) end)
    parent = self()

    id =
      Sandbox.unboxed_run(Repo, fn ->
        id = publish(context, %{revision: 1})
        assert {:ok, _} = Batch.dispatch(context.registry, 1)
        id
      end)

    {worker, monitor} =
      spawn_monitor(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Process.put(:slow_owner, parent)
          EventHub.consume(context.registry, :slow, 0, 1)
        end)
      end)

    assert_receive :inside, 2_000
    Process.exit(worker, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^worker, :killed}, 2_000

    Sandbox.unboxed_run(Repo, fn ->
      row = Repo.one!(from(w in Model.WorkItem, where: w.event_id == ^id, lock: "FOR UPDATE"))
      assert row.status == :pending
      assert row.claim_generation == 0

      refute Repo.exists?(
               from(p in Model.Progress,
                 where: p.listener_key == "fixture" and p.target_key == ^id
               )
             )

      assert {:ok, [%{status: :completed, attempts: 1}]} =
               EventHub.consume(context.registry, :slow, 0, 1)

      assert {:ok, []} = EventHub.consume(context.registry, :slow, 0, 1)
    end)
  end

  test "领取只使用自己的事务，拒绝空角色和越界参数" do
    assert {:error, :invalid_queue} = WorkItems.claim_batch("", 0, 1)
    assert {:error, :invalid_queue} = WorkItems.claim_batch("notices", -1, 1)
    assert {:error, :invalid_queue} = Progress.claim_batch(nil, 1)
    assert {:error, :invalid_limit} = Progress.claim_batch("search", 101)
    assert {:error, :invalid_limit} = Progress.claim_batch("search", 0)

    assert {:error, :transaction_owner_required} =
             Repo.transact_result(fn -> WorkItems.claim_batch("notices", 0, 1) end)
  end
end
