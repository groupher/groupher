defmodule GroupherServer.EventHubWorkTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Handoff, Model, Progress, Registry, WorkItems}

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

  defmodule Audit do
    use GroupherServer.EventHub, key: :trail
    listen([:published])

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

  defp handoff(context, attributes \\ %{}) do
    id = publish(context, attributes)
    {:ok, evidence} = EventHub.handoff(context.registry, id, %{})
    {id, evidence}
  end

  test "非法来源身份和扫描上限返回业务错误", context do
    for id <- [nil, "", "invalid", <<0::128>>] do
      assert {:error, :invalid_event_id} = EventHub.handoff(context.registry, id, %{})
    end

    for limit <- [nil, 0, 501] do
      assert {:error, :invalid_limit} = Handoff.due(limit)
    end
  end

  test "已知目标与动态范围有独立工作键，重复交接只返回首次去向", context do
    id = publish(context)
    keys = [{:target, {:user, [1]}}, {:target, {:user, ["1"]}}, {:scope, {:binding, [1]}}]
    assert {:ok, evidence} = EventHub.handoff(context.registry, id, %{notices: keys})

    assert %{"listeners" => %{"notices" => %{"items" => items}, "search" => %{"requested" => 1}}} =
             evidence

    assert length(Enum.uniq(items)) == 3
    assert {:ok, ^evidence} = EventHub.handoff(registry([Audit]), id, %{})
    assert %{handoff: ^evidence, attempts: 1} = Repo.get!(Model.Event, id)
    assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id == ^id), :count) == 3
    assert progress(context).requested == 1
    {_, _} = handoff(context, %{binding: 2})
    assert progress(context, 2).requested == 1
    assert progress(context).requested == 1
  end

  test "显式零监听可确认，漏装与新增路由隔离且无半份工作", context do
    empty = %{context | registry: registry([])}
    {_, evidence} = handoff(empty)
    assert evidence == %{"unused" => true}

    for {revision, listeners} <- [{2, []}, {3, [Notices]}, {4, [Search, Notices, Audit]}] do
      id = publish(context, %{revision: revision})
      assert {:error, :invalid_route} = EventHub.handoff(registry(listeners), id, %{})

      assert %{dispatch_status: :failed, failure_generation: 1, handoff: nil} =
               Repo.get!(Model.Event, id)

      assert {:error, :dispatch_failed} = EventHub.handoff(context.registry, id, %{})
      refute Repo.get_by(Model.WorkItem, event_id: id)
    end

    id = publish(context, %{revision: 5})
    assert {:error, :unknown_event} = EventHub.handoff(EventHub.registry!(), id, %{})
    assert Repo.get!(Model.Event, id).last_error_code == "unknown_event"
    refute progress(context)
  end

  test "拒绝超量路由、未知监听器及过大用途声明", context do
    {:ok, contract} = Registry.event(context.registry, :published, 1)

    assert {:error, :too_many_listeners} =
             Registry.routes(context.registry, %{
               contract
               | listeners: List.duplicate(:notices, 33)
             })

    missing = %{context.registry | listeners: Map.delete(context.registry.listeners, :search)}
    assert {:error, :unknown_listener} = Registry.routes(missing, contract)

    assert {:error, :routes_too_large} =
             Registry.routes(context.registry, %{
               contract
               | listeners: [],
                 unused_reason: String.duplicate("a", 16_384)
             })

    id = publish(context)
    assert {:error, :unknown_listener} = EventHub.handoff(missing, id, %{})
    assert %{dispatch_status: :failed, failure_generation: 1} = Repo.get!(Model.Event, id)
    refute Repo.get_by(Model.WorkItem, event_id: id)
  end

  test "拒绝未知去向、重复子项、非法维度及过大交接凭据", context do
    bad = [
      %{other: []},
      %{search: [{:target, {:article, [1]}}]},
      %{notices: []},
      %{notices: [{:scope, {:article, [nil]}}]},
      %{notices: List.duplicate({:scope, {:article, [1]}}, 2)},
      %{notices: for(n <- 1..65, do: {:target, {:user, [n]}})},
      %{
        notices:
          for(
            n <- 1..32,
            do:
              {:target,
               {:user,
                [
                  n,
                  String.duplicate("a", 128),
                  String.duplicate("b", 128),
                  String.duplicate("c", 128),
                  String.duplicate("d", 128)
                ]}}
          )
      }
    ]

    for {items, revision} <- Enum.with_index(bad, 1) do
      id = publish(context, %{revision: revision})
      assert {:error, _} = EventHub.handoff(context.registry, id, items)
      assert Repo.get!(Model.Event, id).dispatch_status == :failed
      refute Repo.get_by(Model.WorkItem, event_id: id)
    end

    id = publish(context, %{revision: 8})
    assert {:error, :handoff_too_large} = EventHub.handoff(context.registry, id, List.last(bad))
    assert Repo.get!(Model.Event, id).last_error_code == "handoff_too_large"

    refute progress(context)
  end

  test "第三个去向冲突时撤销前两项，来源仍待派发", context do
    context = %{context | registry: registry([Audit, Notices, Search])}
    id = publish(context)
    now = DateTime.utc_now(:second)

    Repo.insert!(%Model.WorkItem{
      id: Ecto.UUID.generate(),
      event_id: id,
      listener_key: "trail",
      item_key: "main",
      available_at: now
    })

    assert {:error, :incomplete_registration} = EventHub.handoff(context.registry, id, %{})

    assert %{dispatch_status: :pending, handoff: nil, failure_generation: 0} =
             Repo.get!(Model.Event, id)

    refute Repo.get_by(Model.WorkItem, event_id: id, listener_key: "notices")
    refute progress(context)
  end

  test "领取后又有新请求，不能超出持久快照，部分推进保留最早等待", context do
    for revision <- 1..10, do: handoff(context, %{revision: revision})
    pending = progress(context)
    assert {:ok, claim} = Progress.claim(pending.id)
    assert claim.captured_requested == 10
    for revision <- 11..12, do: handoff(context, %{revision: revision})
    assert {:error, _} = Progress.confirm(claim.id, claim.claim_generation, 12)
    assert {:ok, partial} = Progress.confirm(claim.id, claim.claim_generation, 10)
    assert partial.applied == 10
    assert partial.requested == 12
    assert partial.oldest_pending_at == pending.oldest_pending_at

    assert {:error, :stale_claim} =
             Progress.fail(claim.id, claim.claim_generation, :late, :terminal)

    assert {:ok, next} = Progress.claim(claim.id)
    assert {:ok, final} = Progress.confirm(next.id, next.claim_generation, 12)
    assert is_nil(final.oldest_pending_at)
    assert {:error, :not_claimable} = Progress.claim(final.id)
  end

  test "到期、重领、退避与失败代次不被新请求覆盖", context do
    {id, _} = handoff(context)
    item = Repo.get_by!(Model.WorkItem, event_id: id)
    assert {:ok, claimed} = WorkItems.claim(item.id)

    for reason <- [nil, true, false, "bad", :"", :" ", :"bad\n", :"bad\r\n", {:error, :bad}] do
      assert {:error, :invalid_failure} =
               WorkItems.fail(item.id, claimed.claim_generation, reason, :terminal)
    end

    assert {:error, :invalid_failure} =
             WorkItems.fail(item.id, claimed.claim_generation, :busy, -1)

    assert {:error, :invalid_failure} =
             WorkItems.fail(item.id, claimed.claim_generation, :busy, 86_401)

    assert {:error, :invalid_claim} = WorkItems.claim(nil)
    assert {:error, :invalid_claim} = WorkItems.confirm(item.id, nil)
    assert {:error, :invalid_coverage} = Progress.confirm(item.id, 1, 9_223_372_036_854_775_808)
    assert %{status: :claimed, failure_generation: 0} = Repo.get!(Model.WorkItem, item.id)
    old = DateTime.add(DateTime.utc_now(:second), -60, :second)
    Repo.update!(Ecto.Changeset.change(claimed, lease_until: old))
    assert {:error, :stale_claim} = WorkItems.confirm(item.id, claimed.claim_generation)
    assert {:ok, renewed} = WorkItems.claim(item.id)
    assert renewed.claim_generation == claimed.claim_generation + 1

    assert {:error, :stale_claim} =
             WorkItems.fail(item.id, claimed.claim_generation, :old, :terminal)

    assert {:ok, done} = WorkItems.confirm(item.id, renewed.claim_generation)
    assert done.status == :completed

    target = progress(context)
    assert {:ok, current} = Progress.claim(target.id)
    assert {:ok, delayed} = Progress.fail(target.id, current.claim_generation, :busy, 600)
    handoff(context, %{revision: 2})
    assert progress(context).available_at == delayed.available_at
    assert {:error, :not_claimable} = Progress.claim(target.id)
    Repo.update!(Ecto.Changeset.change(progress(context), available_at: old))
    assert {:ok, second} = Progress.claim(target.id)

    assert {:ok, failed} =
             Progress.fail(target.id, second.claim_generation, :exhausted, :terminal)

    handoff(context, %{revision: 3})
    assert %{status: :failed, requested: 3, failure_generation: 1} = progress(context)
    assert progress(context).oldest_pending_at == failed.oldest_pending_at
    assert {:error, :not_claimable} = Progress.claim(target.id)
  end

  test "未来可用时间阻止扫描和交接，未尝试时不消耗失败代次", context do
    id = publish(context)
    now = DateTime.utc_now(:second)
    record = Repo.get!(Model.Event, id)
    Repo.update!(Ecto.Changeset.change(record, available_at: DateTime.add(now, 600, :second)))
    assert {:ok, due} = Handoff.due(500)
    refute id in due
    assert {:error, :not_due} = EventHub.handoff(context.registry, id, %{})

    assert %{dispatch_status: :pending, failure_generation: 0, attempts: 0} =
             Repo.get!(Model.Event, id)
  end

  test "并发重复交接及不同来源汇入同一个目标", context do
    on_exit(fn -> cleanup(context) end)

    [a, b] =
      Sandbox.unboxed_run(Repo, fn ->
        [publish(context), publish(context, %{revision: 2})]
      end)

    parent = self()

    tasks =
      for id <- [a, a, b] do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, {:ready, self()})

            receive do
              :go -> EventHub.handoff(context.registry, id, %{})
            after
              5_000 -> {:error, :barrier_timeout}
            end
          end)
        end)
      end

    for _ <- tasks do
      assert_receive {:ready, pid}, 5_000
      send(pid, :go)
    end

    assert [{:ok, one}, {:ok, one}, {:ok, two}] = Task.await_many(tasks, 15_000)

    assert Enum.sort([
             one["listeners"]["search"]["requested"],
             two["listeners"]["search"]["requested"]
           ]) == [1, 2]

    Sandbox.unboxed_run(Repo, fn ->
      assert progress(context).requested == 2
      assert Repo.aggregate(from(w in Model.WorkItem, where: w.event_id in ^[a, b]), :count) == 2
    end)
  end

  test "较小 ID 晚提交，下一轮仍能发现未交接来源", context do
    on_exit(fn -> cleanup(context) end)
    parent = self()
    [smaller, larger] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])

    task =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            id = publish(context)

            {1, _} =
              Repo.update_all(from(e in Model.Event, where: e.id == ^id), set: [id: smaller])

            send(parent, :inserted)

            receive do
              :commit -> {:ok, :committed}
            after
              5_000 -> {:error, :barrier_timeout}
            end
          end)
        end)
      end)

    assert_receive :inserted, 5_000

    Sandbox.unboxed_run(Repo, fn ->
      id = publish(context, %{revision: 2})
      {1, _} = Repo.update_all(from(e in Model.Event, where: e.id == ^id), set: [id: larger])
      assert {:ok, due} = Handoff.due(500)
      assert larger in due
      refute smaller in due
      assert {:ok, _} = EventHub.handoff(context.registry, larger, %{})
    end)

    send(task.pid, :commit)
    assert {:ok, :committed} = Task.await(task, 10_000)

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, due} = Handoff.due(500)
      assert smaller in due
      refute larger in due
    end)
  end

  @tag timeout: 45_000
  test "确认与失败在锁等待期间过期，释放行锁后拒绝写入", context do
    on_exit(fn -> cleanup(context) end)

    for {action, revision} <- Enum.with_index([:confirm, :fail], 1) do
      task =
        Sandbox.unboxed_run(Repo, fn ->
          {event_id, _} = handoff(context, %{revision: revision})
          item = Repo.get_by!(Model.WorkItem, event_id: event_id)
          {:ok, claim} = WorkItems.claim(item.id)

          {1, _} =
            Repo.update_all(
              from(w in Model.WorkItem,
                where: w.id == ^item.id,
                update: [
                  set: [
                    lease_until: fragment("clock_timestamp() + interval '2 seconds'")
                  ]
                ]
              ),
              []
            )

          {:ok, task} =
            Repo.transaction(fn ->
              Repo.one!(from(w in Model.WorkItem, where: w.id == ^item.id, lock: "FOR UPDATE"))
              parent = self()

              task =
                Task.async(fn ->
                  Sandbox.unboxed_run(Repo, fn ->
                    pid =
                      Repo.one!(
                        from(w in Model.WorkItem,
                          where: w.id == ^item.id,
                          select: fragment("pg_backend_pid()")
                        )
                      )

                    send(parent, {:querying, pid})

                    case action do
                      :confirm -> WorkItems.confirm(item.id, claim.claim_generation)
                      :fail -> WorkItems.fail(item.id, claim.claim_generation, :late, :terminal)
                    end
                  end)
                end)

              assert_receive {:querying, pid}, 2_000

              wait_until(
                fn ->
                  Repo.exists?(
                    from(a in "pg_stat_activity",
                      where: a.pid == ^pid and a.wait_event_type == "Lock"
                    )
                  )
                end,
                2_000
              )

              assert Repo.exists?(
                       from(w in Model.WorkItem,
                         where: w.id == ^item.id and w.lease_until > fragment("clock_timestamp()")
                       )
                     )

              wait_until(
                fn ->
                  Repo.exists?(
                    from(w in Model.WorkItem,
                      where: w.id == ^item.id and w.lease_until <= fragment("clock_timestamp()")
                    )
                  )
                end,
                6_000
              )

              task
            end)

          {task, item.id}
        end)

      {worker, item_id} = task
      assert {:error, :stale_claim} = Task.await(worker, 5_000)

      Sandbox.unboxed_run(Repo, fn ->
        assert %{status: :claimed, failure_generation: 0, completed_at: nil} =
                 Repo.get!(Model.WorkItem, item_id)
      end)
    end
  end

  @tag timeout: 30_000
  test "领取等待行锁后按数据库时间发放完整租约", context do
    on_exit(fn -> cleanup(context) end)

    {worker, released_at} =
      Sandbox.unboxed_run(Repo, fn ->
        {id, _} = handoff(context)
        item = Repo.get_by!(Model.WorkItem, event_id: id)

        {:ok, result} =
          Repo.transaction(fn ->
            Repo.one!(from(w in Model.WorkItem, where: w.id == ^item.id, lock: "FOR UPDATE"))
            parent = self()

            task =
              Task.async(fn ->
                Sandbox.unboxed_run(Repo, fn ->
                  pid =
                    Repo.one!(
                      from(w in Model.WorkItem,
                        where: w.id == ^item.id,
                        select: fragment("pg_backend_pid()")
                      )
                    )

                  send(parent, {:querying, pid})
                  WorkItems.claim(item.id)
                end)
              end)

            assert_receive {:querying, pid}, 2_000

            wait_until(
              fn ->
                Repo.exists?(
                  from(a in "pg_stat_activity",
                    where: a.pid == ^pid and a.wait_event_type == "Lock"
                  )
                )
              end,
              2_000
            )

            # 等数据库秒边界，仍能区分等锁前和释放后的租约起点。
            wait_until(
              fn ->
                Repo.exists?(
                  from(a in "pg_stat_activity",
                    where:
                      a.pid == ^pid and
                        fragment("date_trunc('second', clock_timestamp())") >
                          fragment("date_trunc('second', ?)", a.query_start)
                  )
                )
              end,
              2_000
            )

            released_at =
              Repo.one!(
                from(w in Model.WorkItem,
                  where: w.id == ^item.id,
                  select: type(fragment("date_trunc('second', clock_timestamp())"), :utc_datetime)
                )
              )

            {task, released_at}
          end)

        result
      end)

    assert {:ok, claim} = Task.await(worker, 5_000)
    assert DateTime.diff(claim.lease_until, released_at) >= 30
    assert DateTime.diff(claim.lease_until, claim.updated_at) == 30
  end

  defp wait_until(check, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout
    poll_until(check, deadline)
  end

  defp poll_until(check, deadline) do
    unless check.() do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(20)
      poll_until(check, deadline)
    end
  end

  defp cleanup(context) do
    Sandbox.unboxed_run(Repo, fn ->
      events = from(e in Model.Event, where: e.operation_ref == ^context.meta.operation_ref)
      ids = Repo.all(from(e in events, select: e.id))
      Repo.delete_all(from(w in Model.WorkItem, where: w.event_id in ^ids))
      Repo.delete_all(events)
      if target = progress(context), do: Repo.delete!(target)
    end)
  end
end
