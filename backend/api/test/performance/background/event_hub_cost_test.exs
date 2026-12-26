defmodule GroupherServer.Performance.EventHubCostTest do
  @moduledoc """
  独立测试库逐项短事务与跨事务租约的配对对照。
  只测合成工作，不启动调度或外部服务。

      准备来源 -> 交接 -> 逐项确认 -> 目标确认 -> 对账与清理
  """

  use ExUnit.Case, async: false
  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{EventHub, Repo}
  alias EventHub.{Batch, Model, Persist, Registry, Runner}

  @moduletag :performance
  @moduletag skip: System.get_env("EVENT_HUB_COST") != "1"
  @moduletag timeout: 900_000

  defmodule Facts do
    use GroupherServer.EventHub

    event(:changed,
      required: [:article, :revision],
      identity: [:article, :revision],
      compare: [],
      validator: :valid?
    )

    def valid?(data), do: is_binary(data.article) and is_integer(data.revision)
  end

  defmodule Effect do
    use GroupherServer.EventHub, key: :effect
    listen([:changed])

    @impl true
    def handle_batch(inputs) do
      {:ok, Enum.map(inputs, &%{claim: &1.claim, result: {:ok, :completed}})}
    end
  end

  defmodule Target do
    use GroupherServer.EventHub, key: :target
    listen([:changed])

    @impl true
    def merge_key(event), do: {:article, [event.payload.article]}

    @impl true
    def handle_batch(inputs) do
      {:ok, Enum.map(inputs, &%{claim: &1.claim, result: {:ok, {:covered, &1.claim.requested}}})}
    end
  end

  setup do
    config = Repo.config()
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert config[:database] == target[:database]
    assert config[:hostname] == "127.0.0.1"
    assert String.ends_with?(config[:database], "_test")
    assert System.fetch_env!("EVENT_HUB_COST_REPORT") != ""
    assert Application.get_env(:groupher_server, :event_hub_signals, false) == false

    registry =
      Registry.assemble!([Facts, Effect, Target], [effect: :runner, target: :runner], [], [], %{
        instance: "test",
        build: "cost"
      })

    %{registry: registry}
  end

  @tag :batch_cost
  test "固定目标分布下独立记录交接、逐项与目标执行", %{registry: registry} do
    samples = String.to_integer(System.fetch_env!("EVENT_HUB_COST_SAMPLES"))
    assert samples in 1..100

    for size <- [10, 100], shape <- [:hot, :cold, :mixed], round <- 0..samples do
      order = if rem(round, 2) == 0, do: [:short, :lease], else: [:lease, :short]

      for mode <- order do
        sample = Sandbox.unboxed_run(Repo, fn -> sample(registry, size, shape, mode) end)
        record(Map.merge(sample, %{size: size, shape: shape, mode: mode, round: round}))
      end
    end
  end

  @tag :lock_cost
  test "持锁跳过与领取后锁等待独立采样", %{registry: registry} do
    samples = String.to_integer(System.fetch_env!("EVENT_HUB_COST_SAMPLES"))
    assert samples in 1..100

    for round <- 0..samples,
        scenario <- [:short_skip, :lease_skip, :lease_confirm, :hot_dispatch] do
      sample = Sandbox.unboxed_run(Repo, fn -> contention(registry, scenario) end)
      record(Map.merge(sample, %{round: round, scenario: scenario}))
    end
  end

  defp contention(registry, scenario) do
    article = Ecto.UUID.generate()
    key = Jason.encode!([:target, :article, [article]])

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second)
    }

    try do
      ids =
        for revision <- 1..10 do
          {:ok, event} =
            Repo.transact_result(fn ->
              EventHub.persist(
                registry,
                :changed,
                1,
                %{article: article, revision: revision},
                meta
              )
            end)

          event.id
        end

      assert {:ok, _} = Batch.dispatch(registry, 10)

      case scenario do
        :hot_dispatch ->
          {:ok, _} =
            Repo.transact_result(fn ->
              EventHub.persist(registry, :changed, 1, %{article: article, revision: 11}, meta)
            end)

          target = Repo.get_by!(Model.Progress, listener_key: "target", target_key: key)

          {sample, result} =
            wait_for_release(Model.Progress, target.id, fn -> Batch.dispatch(registry, 1) end)

          assert %{dispatched: [_]} = result
          assert Repo.get!(Model.Progress, target.id).requested == 11
          sample

        :lease_confirm ->
          {:ok, claimed} = EventHub.WorkItems.claim_batch("effect", 0, 10)
          [first | _] = Enum.sort_by(claimed, & &1.id)

          {sample, result} =
            wait_for_release(Model.WorkItem, first.id, fn ->
              Runner.run(registry, :effect, claimed)
            end)

          assert length(result) == 10
          assert Enum.all?(result, &(&1.status == :completed))
          sample

        skip ->
          mode = if skip == :short_skip, do: :short, else: :lease
          locked = Repo.get_by!(Model.WorkItem, event_id: hd(ids))

          {:ok, {sample, rows}} =
            Repo.transaction(fn ->
              Repo.one!(from(w in Model.WorkItem, where: w.id == ^locked.id, lock: "FOR UPDATE"))

              task =
                Task.async(fn ->
                  Sandbox.unboxed_run(Repo, fn ->
                    measure(fn -> execute(registry, mode, 10) end)
                  end)
                end)

              Task.await(task, 5_000)
            end)

          assert length(rows) == 9
          refute Enum.any?(rows, &(&1.id == locked.id))
          assert {:ok, [last]} = execute(registry, mode, 10)
          assert last.id == locked.id
          Map.put(sample, :skipped, 1)
      end
    after
      cleanup(meta.operation_ref, [key])
    end
  end

  defp wait_for_release(model, id, run) do
    owner = self()

    {:ok, {task, blocked_us}} =
      Repo.transaction(fn ->
        Repo.one!(from(w in model, where: w.id == ^id, lock: "FOR UPDATE"))

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              pid =
                Repo.one!(
                  from(w in model, where: w.id == ^id, select: fragment("pg_backend_pid()"))
                )

              send(owner, {:ready, pid})
              measure(run)
            end)
          end)

        assert_receive {:ready, pid}, 2_000
        wait_until_blocked(pid, System.monotonic_time(:millisecond) + 2_000)
        {elapsed, _} = :timer.tc(fn -> Process.sleep(15) end)
        {task, elapsed}
      end)

    {sample, result} = Task.await(task, 5_000)
    {Map.put(sample, :blocked_us, blocked_us), result}
  end

  defp wait_until_blocked(pid, deadline) do
    unless Repo.exists?(
             from(a in "pg_stat_activity", where: a.pid == ^pid and a.wait_event_type == "Lock")
           ) do
      assert System.monotonic_time(:millisecond) < deadline
      Process.sleep(1)
      wait_until_blocked(pid, deadline)
    end
  end

  defp sample(registry, size, shape, mode) do
    targets = targets(size, shape)

    meta = %EventHub.Meta{
      operation_ref: Ecto.UUID.generate(),
      occurred_at: DateTime.utc_now(:second)
    }

    keys = Enum.map(Enum.uniq(targets), &Jason.encode!([:target, :article, [&1]]))

    try do
      assert {:ok, ids} =
               Repo.transact_result(fn ->
                 ids =
                   for {article, revision} <- Enum.with_index(targets, 1) do
                     {:ok, event} =
                       EventHub.persist(
                         registry,
                         :changed,
                         1,
                         %{article: article, revision: revision},
                         meta
                       )

                     event.id
                   end

                 {:ok, ids}
               end)

      {dispatch, %{dispatched: dispatched}} = measure(fn -> Batch.dispatch(registry, size) end)
      assert Enum.sort(dispatched) == Enum.sort(ids)
      {effect, rows} = measure(fn -> execute(registry, mode, size) end)
      assert Enum.sort(Enum.map(rows, & &1.event_id)) == Enum.sort(ids)
      assert Enum.all?(rows, &(&1.status == :completed and &1.attempts == 1))
      {target, progress} = measure(fn -> Runner.consume(registry, :target, 0, size) end)
      assert length(progress) == length(keys)
      assert Enum.all?(progress, &(&1.applied == &1.requested and is_nil(&1.oldest_pending_at)))
      assert Enum.sum_by(progress, & &1.applied) == size
      %{dispatch: dispatch, effect: effect, target: target, targets: length(keys)}
    after
      cleanup(meta.operation_ref, keys)
    end
  end

  defp targets(size, :hot), do: List.duplicate(Ecto.UUID.generate(), size)
  defp targets(size, :cold), do: for(_ <- 1..size, do: Ecto.UUID.generate())
  defp targets(size, :mixed), do: targets(div(size * 8, 10), :hot) ++ targets(div(size, 5), :cold)

  defp execute(registry, :lease, size), do: Runner.consume(registry, :effect, 0, size)

  defp execute(registry, :short, size) do
    Repo.transact_result(fn ->
      items =
        Repo.all(
          from(w in Model.WorkItem,
            where:
              w.listener_key == "effect" and w.partition == 0 and w.status == :pending and
                w.available_at <= fragment("statement_timestamp()"),
            order_by: [w.available_at, w.id],
            lock: "FOR UPDATE SKIP LOCKED",
            limit: ^size
          )
        )

      ids = Enum.map(items, & &1.event_id)

      sources =
        Repo.all(from(e in Model.Event, where: e.id in ^ids and e.dispatch_status == :dispatched))

      by_id = Map.new(sources, &{&1.id, &1})

      inputs =
        for item <- items do
          source = Map.fetch!(by_id, item.event_id)
          assert item.item_key in source.handoff["listeners"]["effect"]["items"]
          {:ok, contract} = Registry.event(registry, source.type, source.payload_version)
          {:ok, routes} = Registry.routes(registry, contract)
          assert routes == source.expected_routes
          {:ok, event} = Persist.runtime_event(contract, source)
          meta = %{EventHub.Event.callback_meta(event) | item_key: item.item_key}

          %{
            event: event,
            meta: meta,
            claim: %{identity: item.id, generation: item.claim_generation + 1}
          }
        end

      {:ok, reports} = Effect.handle_batch(inputs)
      assert reports == Enum.map(inputs, &%{claim: &1.claim, result: {:ok, :completed}})
      item_ids = Enum.map(items, & &1.id)

      {count, updated} =
        Repo.update_all(
          from(w in Model.WorkItem,
            where: w.id in ^item_ids and w.status == :pending,
            update: [
              set: [
                status: :completed,
                updated_at: fragment("date_trunc('second', clock_timestamp())"),
                completed_at: fragment("date_trunc('second', clock_timestamp())")
              ],
              inc: [attempts: 1, claim_generation: 1]
            ],
            select: w
          ),
          []
        )

      assert count == length(item_ids)
      {:ok, updated}
    end)
  end

  defp measure(run) do
    start_lsn = lsn()
    {elapsed, {:ok, result}} = :timer.tc(run)
    end_lsn = lsn()
    {%{elapsed_us: elapsed, wal_bytes: end_lsn - start_lsn}, result}
  end

  defp lsn do
    value =
      Repo.one!(
        from(s in fragment("pg_current_wal_insert_lsn()"), select: fragment("?::text", s))
      )

    [high, low] = String.split(value, "/")
    String.to_integer(high, 16) * 4_294_967_296 + String.to_integer(low, 16)
  end

  defp cleanup(operation, keys) do
    events = from(e in Model.Event, where: e.operation_ref == ^operation)
    ids = Repo.all(from(e in events, select: e.id))
    Repo.delete_all(from(w in Model.WorkItem, where: w.event_id in ^ids))

    Repo.delete_all(
      from(p in Model.Progress, where: p.listener_key == "target" and p.target_key in ^keys)
    )

    Repo.delete_all(events)
  end

  defp record(sample) do
    File.write!(System.fetch_env!("EVENT_HUB_COST_REPORT"), Jason.encode!(sample) <> "\n", [
      :append
    ])
  end
end
