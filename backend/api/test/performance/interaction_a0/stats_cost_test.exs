Code.require_file("../../../../../scripts/experiments/interaction-a0/stats.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/boundary.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/runtime.exs", __DIR__)
Code.require_file("../../../../../scripts/experiments/interaction-a0/stats-cost.exs", __DIR__)

defmodule InteractionA0.StatsCostTest do
  use ExUnit.Case, async: false
  alias GroupherServer.Repo
  alias InteractionA0.{Stats, StatsCost}
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_STATS_COST") != "1"
  @moduletag timeout: 900_000

  setup_all do
    {:ok, runtime} = InteractionA0.Runtime.prepare()
    on_exit(fn -> InteractionA0.Runtime.restore(runtime) end)
    Ecto.Migrator.up(Repo, 20_991_218_000_001, InteractionA0.Migration, log: false)
    :ok
  end

  test "paired size and partial batch publication cost with actual plans" do
    report = System.fetch_env!("A0_STATS_COST_REPORT")
    File.write!(report <> ".ndjson", "")

    rows =
      for size <- [0, 1, 10, 1000, 10_000],
          batch <- [1, 5, 10, 25, 50, 100, 500],
          repeat <- 1..3,
          strategy <-
            if(repeat == 2, do: [:rebuild, :incremental], else: [:incremental, :rebuild]) do
        actual_batch = min(size + 1, batch)
        target = prepare_target(size, actual_batch)
        measured = StatsCost.measure(target, batch, strategy)
        assert measured.sql_count > 0
        assert measured.modified_rows == actual_batch + 4
        assert measured.hold_lower_us >= 0 and measured.hold_upper_us >= measured.hold_lower_us
        assert measured.connection_occupied_upper_us >= measured.connection_occupied_lower_us
        assert Stats.pending(target) == 0
        assert %{count: count, cardinality: count} = Stats.snapshot(target)
        assert count == size + actual_batch

        # 同形独立目标用于带 ANALYZE 的写计划；回滚不污染已测量目标及其成本。
        twin = prepare_target(size, actual_batch)
        plans = StatsCost.plans(twin, size, actual_batch, batch, strategy)
        assert %{count: ^size} = Stats.snapshot(twin)
        assert Stats.pending(twin) == actual_batch

        sample =
          Map.merge(measured, %{
            size: size,
            batch: batch,
            actual_batch: actual_batch,
            strategy: strategy,
            repeat: repeat,
            final_count: count,
            plans: plans
          })

        File.write!(report <> ".ndjson", Jason.encode!(sample) <> "\n", [:append])
        sample
      end

    assert length(rows) == 210

    File.write!(
      report,
      Jason.encode!(%{
        scope:
          "isolated Bitmap publication protocol; active-row fixture, not production Fact/Receipt or GraphQL cost",
        cpu_scope:
          "publishing backend only, includes one PID lookup; centisecond OS resolution, explicit bounds; excludes global WAL/checkpoint workers",
        wal_scope:
          "shared cluster immediate insertion-LSN interval is an upper bound, not attributed publication WAL; this Ecto explain adapter does not expose WAL options",
        plan_wal_bytes: nil,
        lock_scope:
          "hold lower: lock reply to pre-commit callback; upper: before lock statement to committed return; lock wait only bounded by full lock-statement interval",
        connection_scope:
          "checkout callback interval with one PID probe; upper includes instrumentation and pool release; queue timing sample counts retained",
        plan_scope:
          "same-shape independent twin target, EXPLAIN ANALYZE BUFFERS; write plan rolled back",
        rows: rows
      }) <> "\n"
    )
  end

  defp prepare_target(size, actual_batch) do
    target = System.system_time(:microsecond) + System.unique_integer([:positive, :monotonic])

    if size > 0 do
      Repo.insert_all(
        "a0_facts",
        for(actor <- 1..size, do: %{target_id: target, actor_id: actor * 17, active: true})
      )
    end

    assert {:ok, _} = Stats.publish(target, 1, :rebuild)

    for actor <- (size + 1)..(size + actual_batch) do
      assert {:ok, %{changed: true}} = Stats.write(target, actor * 17, true, Ecto.UUID.generate())
    end

    target
  end
end
