defmodule GroupherServer.EventHubQueueTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Jobs, Performance, Repo}
  alias EventHub.{Batch, Model, Progress, Registry, Runner, WorkItems}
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
