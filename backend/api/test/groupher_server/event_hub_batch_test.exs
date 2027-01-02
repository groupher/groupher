defmodule GroupherServer.EventHubBatchTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Performance, Repo}
  alias EventHub.{Batch, Model, Progress, Registry, WorkItems}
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
    def handle_batch(_), do: {:ok, []}
  end

  defmodule Notices do
    use GroupherServer.EventHub, key: :notices
    listen([:published])

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  defmodule Expanded do
    use GroupherServer.EventHub, key: :notices
    listen([:published])

    @impl true
    def work_keys(event) do
      [
        {:target, {:user, [event.payload.revision]}},
        {:scope, {:binding, [event.payload.binding]}}
      ]
    end

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  defmodule ManyTargets do
    use GroupherServer.EventHub, key: :notices
    listen([:published])

    @impl true
    def work_keys(event) do
      for user <- 1..event.payload.binding, do: {:target, {:user, [user]}}
    end

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  defmodule FirstIsolated do
    use GroupherServer.EventHub, key: :first_isolated, isolated: true, test_only: true

    event(:first_source,
      required: [:article],
      identity: [:article],
      compare: [],
      validator: :valid?
    )

    listen([:first_source])
    def valid?(payload), do: is_binary(payload.article)

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  defmodule SecondIsolated do
    use GroupherServer.EventHub, key: :second_isolated, isolated: true, test_only: true

    event(:second_source,
      required: [:article],
      identity: [:article],
      compare: [],
      validator: :valid?
    )

    listen([:second_source])
    def valid?(payload), do: is_binary(payload.article)

    @impl true
    def handle(_, _), do: {:ok, :completed}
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

  defp publish(context, attributes \\ %{}) do
    data = Map.merge(context.payload, attributes)

    {:ok, event} =
      Repo.transact_result(fn ->
        EventHub.persist(context.registry, :published, 1, data, context.meta)
      end)

    event.id
  end

  defp progress(context, binding \\ 1) do
    target = Jason.encode!([:target, :article, [context.payload.article, binding]])
    Repo.get_by(Model.Progress, listener_key: "search", target_key: target)
  end

  test "停流拒绝丢失原路由，同路由重启保留在途工作", context do
    active = Map.put(context.registry, :scopes, [])
    closed = Map.put(registry([]), :scopes, [])
    id = publish(context)

    assert {:ok, :ready} = EventHub.Cutover.check(active)
    assert {:error, :unowned_event_hub_source} = EventHub.Cutover.check(closed)
    assert Repo.get!(Model.Event, id).dispatch_status == :pending

    assert {:ok, _} = EventHub.handoff(active, id, %{})
    assert {:ok, :ready} = EventHub.Cutover.check(active)
    assert {:error, :unowned_event_hub_work} = EventHub.Cutover.check(closed)
    changed = Map.put(registry([Notices]), :scopes, [])
    assert {:error, :unowned_event_hub_work} = EventHub.Cutover.check(changed)

    item = Repo.get_by!(Model.WorkItem, event_id: id)
    assert {:ok, claimed} = WorkItems.claim(item.id)
    assert {:error, :unowned_event_hub_work} = EventHub.Cutover.check(changed)
    assert {:ok, _} = WorkItems.confirm(claimed.id, claimed.claim_generation)
    assert {:error, :unowned_event_hub_work} = EventHub.Cutover.check(closed)
    assert {:ok, target} = Progress.claim(progress(context).id)
    assert {:ok, _} = Progress.confirm(target.id, target.claim_generation, target.requested)
    assert {:ok, :ready} = EventHub.Cutover.check(closed)
  end

  test "普通补扫对未声明的来源仍记录失败", context do
    id = publish(context)
    Repo.update_all(from(e in Model.Event, where: e.id == ^id), set: [type: "unknown_source"])

    assert {:ok, %{dispatched: [], isolated: [{^id, "unknown_event"}]}} =
             Batch.dispatch(context.registry, 1)

    assert %{dispatch_status: :failed, failure_generation: 1} = Repo.get!(Model.Event, id)
  end

  test "同库多装配只跳过其他已声明来源，未知来源仍须隔离", context do
    identity = %{build: "test", instance: "multi"}
    first = Registry.assemble_isolated!([FirstIsolated], [first_isolated: :runner], [], identity)

    second =
      Registry.assemble_isolated!([SecondIsolated], [second_isolated: :runner], [], identity)

    key = :event_hub_test_assemblies
    old = Application.fetch_env(:groupher_server, key)

    on_exit(fn ->
      case old do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    Application.put_env(:groupher_server, key, [
      context.registry.event_names,
      first.event_names,
      second.event_names
    ])

    ids =
      for {registry, type} <- [{first, :first_source}, {second, :second_source}] do
        assert {:ok, event} =
                 Repo.transact_result(fn ->
                   EventHub.persist(
                     registry,
                     type,
                     1,
                     %{article: context.payload.article},
                     context.meta
                   )
                 end)

        event.id
      end

    [a, b] = ids
    unknown = publish(context)

    Repo.update_all(from(e in Model.Event, where: e.id in ^ids),
      set: [available_at: ~U[2000-01-01 00:00:00Z]]
    )

    Repo.update_all(from(e in Model.Event, where: e.id == ^unknown),
      set: [type: "unknown_source"]
    )

    assert {:ok, %{isolated: [{^unknown, "unknown_event"}]}} =
             Batch.dispatch(context.registry, 10)

    assert Enum.all?(ids, &(Repo.get!(Model.Event, &1).dispatch_status == :pending))
    assert {:ok, %{dispatched: [^a], isolated: []}} = Batch.dispatch(first, 10)
    assert Repo.get!(Model.Event, b).dispatch_status == :pending
    assert {:ok, %{dispatched: [^b], isolated: []}} = Batch.dispatch(second, 10)
    assert Repo.get!(Model.Event, unknown).dispatch_status == :failed
  end

  test "同目标按来源顺序分配代次，独立目标分开，丢确认后重扫不重复", context do
    ids = for revision <- 1..4, do: publish(context, %{revision: revision})
    other = publish(context, %{binding: 2})
    assert {:ok, %{dispatched: ordered, isolated: []}} = Batch.dispatch(context.registry, 10)
    assert Enum.sort(ordered) == Enum.sort([other | ids])
    assert progress(context).requested == 4
    assert progress(context, 2).requested == 1
    assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id in ^ordered), :count) == 5

    requests =
      for id <- ordered, id != other do
        source = Repo.get!(Model.Event, id)
        assert source.attempts == 1
        assert {:ok, evidence} = EventHub.handoff(context.registry, id, %{})
        assert source.handoff == evidence
        evidence["listeners"]["search"]["requested"]
      end

    assert requests == [1, 2, 3, 4]
    assert {:ok, %{dispatched: [], isolated: []}} = Batch.dispatch(context.registry, 10)
    assert progress(context).requested == 4
  end

  test "批量交接按全量去向登记，领取上限保持原快照", context do
    context = %{context | registry: registry([Expanded, Search])}
    first = publish(context)
    second = publish(context, %{revision: 2})
    assert {:ok, _} = Batch.dispatch(context.registry, 2)

    assert Repo.aggregate(
             from(w in Model.WorkItem, where: w.event_id in ^[first, second]),
             :count
           ) == 4

    assert Repo.get!(Model.Event, first).handoff["listeners"]["notices"]["items"] ==
             [Jason.encode!([:scope, :binding, [1]]), Jason.encode!([:target, :user, [1]])]

    assert {:ok, claim} = Progress.claim(progress(context).id)
    next = publish(context, %{revision: 3})
    assert {:ok, %{dispatched: [^next]}} = Batch.dispatch(context.registry, 10)
    assert progress(context).captured_requested == 2
    assert progress(context).requested == 3
    assert {:error, :stale_claim} = Progress.confirm(claim.id, claim.claim_generation, 3)
  end

  test "登记冲突回滚完整批次，保留原有凭据", context do
    ids = [publish(context), publish(context, %{revision: 2})]
    [first, second] = Enum.sort(ids)
    assert {:ok, _} = WorkItems.register(second, "notices", ["main"], DateTime.utc_now(:second))
    assert {:error, :incomplete_registration} = Batch.dispatch(context.registry, 2)
    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id == ^first))
    assert is_nil(progress(context))

    for id <- ids do
      assert %{dispatch_status: :pending, attempts: 0, handoff: nil} = Repo.get!(Model.Event, id)
    end
  end

  test "目标代次超界时撤销已登记工作及其他目标请求", context do
    first = publish(context)
    assert {:ok, %{dispatched: [^first]}} = Batch.dispatch(context.registry, 1)
    current = progress(context)
    Repo.update!(Ecto.Changeset.change(current, requested: 9_223_372_036_854_775_807))
    ids = [publish(context, %{revision: 2}), publish(context, %{binding: 2})]
    assert {:error, :incomplete_registration} = Batch.dispatch(context.registry, 2)
    assert progress(context).requested == 9_223_372_036_854_775_807
    assert is_nil(progress(context, 2))
    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id in ^ids))

    for id <- ids do
      assert %{dispatch_status: :pending, attempts: 0, handoff: nil} = Repo.get!(Model.Event, id)
    end
  end

  test "正常批次固定 SQL 次数，锁源与去向写入顺序稳定", context do
    for size <- [1, 10, 100] do
      for index <- 1..size do
        publish(context, %{revision: index, binding: size})
      end

      {result, sample} =
        SqlCapture.capture(Ecto.UUID.generate(), "event-hub.batch", fn ->
          Batch.dispatch(context.registry, size)
        end)

      assert {:ok, %{dispatched: ids}} = result
      assert length(ids) == size
      assert sample.status == "collected"
      assert SqlCapture.counts(sample.queries)["sql-count"] == 4
      statements = for q <- sample.queries, q.source, do: {q.verb, q.source}

      assert statements == [
               {"SELECT", "event_hub_events"},
               {"INSERT", "event_hub_work_items"},
               {"INSERT", "event_hub_progress"},
               {"UPDATE", "event_hub_events"}
             ]
    end
  end

  test "空批次、非法参数与事务所有权", context do
    assert {:ok, %{dispatched: [], isolated: []}} = Batch.dispatch(context.registry, 1)

    for limit <- [nil, 0, 101] do
      assert {:error, :invalid_batch} = Batch.dispatch(context.registry, limit)
    end

    assert {:error, :transaction_owner_required} =
             Repo.transact_result(fn -> Batch.dispatch(context.registry, 1) end)
  end

  test "坏来源回滚后单独隔离，下一轮保留其他来源", context do
    good = publish(context)
    bad = publish(context, %{revision: 2})
    Repo.update!(Ecto.Changeset.change(Repo.get!(Model.Event, bad), payload: %{"broken" => true}))

    assert {:ok, %{dispatched: [], isolated: [{^bad, _}]}} =
             Batch.dispatch(context.registry, 10)

    assert %{dispatch_status: :failed, attempts: 1, failure_generation: 1, handoff: nil} =
             Repo.get!(Model.Event, bad)

    assert %{dispatch_status: :pending, attempts: 0} = Repo.get!(Model.Event, good)
    assert is_nil(progress(context))
    assert {:ok, %{dispatched: [^good], isolated: []}} = Batch.dispatch(context.registry, 10)
    assert progress(context).requested == 1
  end

  test "锁定最早来源时跳过，释放后重复唤醒只交接一次", context do
    context = %{context | registry: registry([Expanded, Search])}
    on_exit(fn -> cleanup(context) end)
    parent = self()

    [first, other] =
      Sandbox.unboxed_run(Repo, fn ->
        ids = [publish(context), publish(context, %{revision: 2})]
        earlier = DateTime.add(DateTime.utc_now(:second), -30)

        Repo.update_all(from(e in Model.Event, where: e.id == ^hd(ids)),
          set: [available_at: earlier]
        )

        ids
      end)

    owner =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            Repo.one!(from(e in Model.Event, where: e.id == ^first, lock: "FOR UPDATE"))
            send(parent, :locked)

            receive do
              :release -> {:ok, :released}
            after
              5_000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive :locked, 5_000
    result = Sandbox.unboxed_run(Repo, fn -> Batch.dispatch(context.registry, 2) end)
    send(owner.pid, :release)
    assert {:ok, :released} = Task.await(owner)
    assert {:ok, %{dispatched: [^other]}} = result

    workers =
      for _ <- 1..2 do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> Batch.dispatch(context.registry, 2)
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

    results = Task.await_many(workers)
    assert Enum.sort(Enum.map(results, fn {:ok, batch} -> batch.dispatched end)) == [[], [first]]

    Sandbox.unboxed_run(Repo, fn ->
      assert progress(context).requested == 2
      assert Repo.get!(Model.Event, first).handoff["listeners"]["search"]["requested"] == 2
      assert Repo.get!(Model.Event, other).handoff["listeners"]["search"]["requested"] == 1

      assert Repo.aggregate(
               from(w in Model.WorkItem, where: w.event_id in ^[first, other]),
               :count
             ) == 4

      for {id, user} <- [{first, 1}, {other, 2}] do
        expected = [
          Jason.encode!([:scope, :binding, [1]]),
          Jason.encode!([:target, :user, [user]])
        ]

        assert Repo.get!(Model.Event, id).handoff["listeners"]["notices"]["items"] == expected
        assert {:ok, evidence} = EventHub.handoff(context.registry, id, %{})
        assert evidence["listeners"]["notices"]["items"] == expected
      end
    end)
  end

  test "零监听与不同到期时间按来源顺序交接", context do
    context = %{context | registry: registry([])}
    later = publish(context)
    before = publish(context, %{revision: 2})
    future = publish(context, %{revision: 3})
    now = DateTime.utc_now(:second)

    Repo.update_all(from(e in Model.Event, where: e.id == ^before),
      set: [available_at: DateTime.add(now, -60)]
    )

    Repo.update_all(from(e in Model.Event, where: e.id == ^future),
      set: [available_at: DateTime.add(now, 600)]
    )

    assert {:ok, %{dispatched: [^before, ^later]}} = Batch.dispatch(context.registry, 3)
    assert Repo.get!(Model.Event, before).handoff == %{"unused" => true}
    assert Repo.get!(Model.Event, future).dispatch_status == :pending
    assert is_nil(progress(context))
  end

  test "批次总量超界只截断完整来源，首条超界单独隔离", context do
    context = %{context | registry: registry([ManyTargets, Search])}
    ids = for i <- 1..17, do: publish(context, %{binding: 64, revision: i})
    assert {:ok, %{dispatched: first}} = Batch.dispatch(context.registry, 100)
    assert length(first) == 15
    assert {:ok, %{dispatched: second}} = Batch.dispatch(context.registry, 100)
    assert Enum.sort(first ++ second) == Enum.sort(ids)
    assert progress(context, 64).requested == 17
    assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id in ^ids), :count) == 17 * 64
    bad = publish(context, %{binding: 65})

    assert {:ok, %{dispatched: [], isolated: [{^bad, "invalid_items"}]}} =
             Batch.dispatch(context.registry, 100)

    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id == ^bad))
    assert is_nil(progress(context, 65))
  end

  test "已知去向不能被单项默认路由或调用方覆盖", context do
    context = %{context | registry: registry([Expanded, Search])}
    first = publish(context)

    assert {:ok, %{dispatched: [], isolated: [{^first, "invalid_route"}]}} =
             Batch.dispatch(registry([Notices, Search]), 1)

    second = publish(context, %{revision: 2})

    assert {:error, :invalid_items} =
             EventHub.handoff(context.registry, second, %{notices: [{:target, {:user, [1]}}]})

    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id in ^[first, second]))
    assert is_nil(progress(context))
  end

  test "99 条有效来源加 1 条永久非法来源只隔离坏项，原子重扫无重复", context do
    context = %{context | registry: registry([Expanded, Search])}
    ids = for revision <- 1..100, do: publish(context, %{revision: revision})
    bad = Enum.at(ids, 49)
    valid = ids -- [bad]
    Repo.update!(Ecto.Changeset.change(Repo.get!(Model.Event, bad), payload: %{"broken" => true}))
    assert {:ok, %{dispatched: [], isolated: [{^bad, _}]}} = Batch.dispatch(context.registry, 100)

    assert %{dispatch_status: :failed, attempts: 1, failure_generation: 1, handoff: nil} =
             Repo.get!(Model.Event, bad)

    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id in ^ids))
    assert is_nil(progress(context))
    assert {:ok, %{dispatched: done, isolated: []}} = Batch.dispatch(context.registry, 100)
    assert Enum.sort(done) == Enum.sort(valid)
    assert progress(context).requested == 99
    assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id in ^ids), :count) == 198

    for {id, generation} <- Enum.with_index(done, 1) do
      event = Repo.get!(Model.Event, id)
      assert event.attempts == 1
      assert event.handoff["listeners"]["search"]["requested"] == generation
      assert length(event.handoff["listeners"]["notices"]["items"]) == 2
    end

    assert {:ok, %{dispatched: [], isolated: []}} = Batch.dispatch(context.registry, 100)
  end

  test "反向来源顺序仍先锁同一目标，另一目标在等待期间可加锁", context do
    on_exit(fn -> cleanup(context) end)
    parent = self()

    Sandbox.unboxed_run(Repo, fn ->
      for binding <- [1, 2] do
        id = publish(context, %{binding: binding})
        assert {:ok, _} = EventHub.handoff(context.registry, id, %{})
        assert progress(context, binding).requested == 1
      end

      for {binding, seconds} <- [{2, -60}, {1, -30}] do
        id = publish(context, %{binding: binding, revision: 2})

        Repo.update_all(from(e in Model.Event, where: e.id == ^id),
          set: [available_at: DateTime.add(DateTime.utc_now(:second), seconds)]
        )
      end
    end)

    task =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, task} =
          Repo.transaction(fn ->
            first = progress(context, 1)
            second = progress(context, 2)
            Repo.one!(from(p in Model.Progress, where: p.id == ^first.id, lock: "FOR UPDATE"))

            worker =
              Task.async(fn ->
                Sandbox.unboxed_run(Repo, fn ->
                  pid =
                    Repo.one!(
                      from(p in Model.Progress,
                        where: p.id == ^first.id,
                        select: fragment("pg_backend_pid()")
                      )
                    )

                  send(parent, {:querying, pid})
                  Batch.dispatch(context.registry, 2)
                end)
              end)

            assert_receive {:querying, pid}, 2_000
            wait_for_lock(pid, System.monotonic_time(:millisecond) + 2_000)

            Repo.one!(
              from(p in Model.Progress, where: p.id == ^second.id, lock: "FOR UPDATE NOWAIT")
            )

            worker
          end)

        task
      end)

    assert {:ok, %{dispatched: [second, first]}} = Task.await(task)

    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.get!(Model.Event, second).payload["binding"] == 2
      assert Repo.get!(Model.Event, first).payload["binding"] == 1
      assert progress(context, 1).requested == 2
      assert progress(context, 2).requested == 2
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

  test "数据库锁超时撤销整批，所有来源保持可重新领取", context do
    on_exit(fn -> cleanup(context) end)
    parent = self()

    ids =
      Sandbox.unboxed_run(Repo, fn ->
        publish(context)
        assert {:ok, _} = Batch.dispatch(context.registry, 1)
        [publish(context, %{revision: 2}), publish(context, %{binding: 2})]
      end)

    owner =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            target = progress(context)
            Repo.one!(from(p in Model.Progress, where: p.id == ^target.id, lock: "FOR UPDATE"))
            send(parent, :locked)

            receive do
              :release -> {:ok, :released}
            after
              5000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive :locked, 2_000
    :ok = Sandbox.checkout(Repo)
    Repo.one!(from(s in fragment("set_config('lock_timeout', '100ms', true)"), select: 1))
    result = Batch.dispatch(context.registry, 2)
    send(owner.pid, :release)
    assert {:ok, :released} = Task.await(owner)
    assert {:error, :dispatch_unavailable} = result
    assert is_nil(progress(context, 2))
    refute Repo.exists?(from(w in Model.WorkItem, where: w.event_id in ^ids))

    for id <- ids do
      assert %{dispatch_status: :pending, attempts: 0, failure_generation: 0, handoff: nil} =
               Repo.get!(Model.Event, id)
    end

    assert {:ok, %{dispatched: done}} = Batch.dispatch(context.registry, 2)
    assert Enum.sort(done) == Enum.sort(ids)
  end

  test "提交后信号分开记录批次和子项，回滚、重放与停采不计", context do
    on_exit(fn -> cleanup(context) end)
    key = :event_hub_signals
    previous = Application.fetch_env(:groupher_server, key)
    ref = make_ref()

    :ok =
      :telemetry.attach(
        ref,
        [:groupher_server, :event_hub, :dispatch],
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

    Sandbox.unboxed_run(Repo, fn ->
      Application.put_env(:groupher_server, key, true)
      context = %{context | registry: registry([Expanded, Search])}
      first = publish(context)
      second = publish(context, %{revision: 2})
      assert {:ok, _} = Batch.dispatch(context.registry, 2)
      assert_receive {:signal, %{dispatched: 2, isolated: 0, work_items: 4, progress_requests: 2}}
      assert {:ok, _} = Batch.dispatch(context.registry, 2)
      assert {:ok, _} = EventHub.handoff(context.registry, first, %{})
      assert {:ok, _} = EventHub.handoff(context.registry, second, %{})
      refute_received {:signal, _}

      broken = publish(context, %{revision: 3})

      Repo.update!(
        Ecto.Changeset.change(Repo.get!(Model.Event, broken), payload: %{"bad" => true})
      )

      assert {:ok, _} = Batch.dispatch(context.registry, 2)
      assert_receive {:signal, %{dispatched: 0, isolated: 1, work_items: 0, progress_requests: 0}}
      blocked = publish(context, %{revision: 4})

      assert {:ok, _} =
               WorkItems.register(
                 blocked,
                 "notices",
                 [Jason.encode!([:scope, :binding, [1]])],
                 DateTime.utc_now(:second)
               )

      assert {:error, :incomplete_registration} = Batch.dispatch(context.registry, 2)
      refute_received {:signal, _}
      Repo.delete_all(from(w in Model.WorkItem, where: w.event_id == ^blocked))
      Application.put_env(:groupher_server, key, false)
      assert {:ok, %{dispatched: [^blocked]}} = Batch.dispatch(context.registry, 2)
      refute_received {:signal, _}
      assert progress(context).requested == 3
    end)
  end

  def record(_, measurements, _, owner), do: send(owner, {:signal, measurements})

  defp cleanup(context) do
    Sandbox.unboxed_run(Repo, fn ->
      events = from(e in Model.Event, where: e.operation_ref == ^context.meta.operation_ref)
      ids = Repo.all(from(e in events, select: e.id))
      Repo.delete_all(from(w in Model.WorkItem, where: w.event_id in ^ids))
      Repo.delete_all(events)
      for binding <- [1, 2], target = progress(context, binding), do: Repo.delete!(target)
    end)
  end
end
