Code.require_file("../../../../../scripts/experiments/interaction-a0/stats.exs", __DIR__)

defmodule InteractionA0.StatsTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.Repo
  alias InteractionA0.Stats
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 180_000

  setup_all do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    assert target[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"

    Sandbox.mode(Repo, :auto)

    try do
      Ecto.Migrator.up(Repo, 20_991_218_000_001, InteractionA0.Migration, log: false)
    after
      Sandbox.mode(Repo, :manual)
    end

    :ok
  end

  defp isolated(run), do: Sandbox.unboxed_run(Repo, run)

  defp target,
    do: System.system_time(:microsecond) + System.unique_integer([:positive, :monotonic])

  defp command, do: Ecto.UUID.generate()

  test "rollback replay conflict overload" do
    isolated(fn ->
      t = target()
      c = command()
      assert {:error, :injected_failure} = Stats.write(t, 1, true, c, rollback: true)
      assert Stats.pending(t) == 0
      refute Repo.exists?(from(f in "a0_facts", where: f.target_id == ^t))
      assert {:ok, %{changed: true}} = Stats.write(t, 1, true, c)
      assert {:ok, %{replay: true}} = Stats.write(t, 1, true, c, overloaded: true)
      assert {:error, :intent_conflict} = Stats.write(t, 1, false, c)
      fresh = command()
      assert {:error, :overloaded} = Stats.write(t, 2, true, fresh, overloaded: true)

      refute Repo.exists?(
               from(r in "a0_receipts", where: r.command_id == type(^fresh, Ecto.UUID))
             )

      assert {:ok, %{changed: false}} = Stats.write(t, 1, true, command())
      assert Stats.pending(t) == 1
    end)
  end

  test "different actors and same Fact concurrent commands" do
    t = target()

    results =
      1..40
      |> Task.async_stream(
        fn actor -> isolated(fn -> Stats.write(t, actor, true, command()) end) end,
        max_concurrency: 12,
        timeout: 60_000
      )
      |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, {:ok, %{changed: true}}}, &1))

    results =
      1..40
      |> Task.async_stream(
        fn n -> isolated(fn -> Stats.write(t, 1, rem(n, 2) == 0, command()) end) end,
        max_concurrency: 12,
        timeout: 60_000
      )
      |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, {:ok, _}}, &1))

    isolated(fn ->
      Stats.write(t, 1, false, command())
      drain(t, 10)
      assert %{count: 39, cardinality: 39} = Stats.snapshot(t)
    end)
  end

  test "publication rollback repair and concurrent old worker" do
    t = target()

    isolated(fn ->
      assert {:ok, _} = Stats.write(t, 1, true, command())

      assert {:error, :injected_publish_failure} =
               Stats.publish(t, 1, :incremental, rollback: true)

      assert Stats.snapshot(t) == nil
      assert Stats.pending(t) == 1
      assert {:ok, %{revision: 1}} = Stats.publish(t, 1)
      Repo.delete_all(from(s in "a0_stats", where: s.target_id == ^t))
      assert {:ok, %{revision: 2}} = Stats.publish(t, 1, :rebuild)
      assert %{count: 1, revision: 2} = Stats.snapshot(t)
    end)

    parent = self()

    old =
      Task.async(fn ->
        isolated(fn ->
          Stats.publish(t, 1, :rebuild,
            locked: fn ->
              send(parent, :old_locked)

              receive do
                :continue -> :ok
              after
                10_000 -> raise "barrier timed out"
              end
            end
          )
        end)
      end)

    assert_receive :old_locked, 10_000
    isolated(fn -> assert {:ok, _} = Stats.write(t, 1, false, command()) end)
    newer = Task.async(fn -> isolated(fn -> Stats.publish(t, 1) end) end)
    send(old.pid, :continue)
    assert {:ok, _} = Task.await(old, 15_000)
    assert {:ok, _} = Task.await(newer, 15_000)
    isolated(fn -> assert %{count: 0, cardinality: 0, revision: 4} = Stats.snapshot(t) end)
  end

  test "bitmap size partial and full batch matrix" do
    isolated(fn ->
      rows =
        for size <- [0, 1, 10, 1000, 10000],
            batch <- [1, 5, 10, 25, 50, 100, 500],
            strategy <- [:incremental, :rebuild] do
          t = target()

          if size > 0,
            do:
              Repo.insert_all(
                "a0_facts",
                for(actor <- 1..size, do: %{target_id: t, actor_id: actor * 17, active: true})
              )

          {:ok, _} = Stats.publish(t, 1, :rebuild)
          n = min(size + 1, batch)

          for actor <- (size + 1)..(size + n),
              do: assert({:ok, _} = Stats.write(t, actor * 17, true, command()))

          measured = Stats.measure(fn -> Stats.publish(t, batch, strategy) end)
          snapshot = Stats.snapshot(t)
          assert snapshot.count == size + n
          assert snapshot.cardinality == snapshot.count
          assert Stats.pending(t) == 0
          Map.merge(measured, %{size: size, batch: batch, actual_batch: n, strategy: strategy})
        end

      File.write!(
        System.fetch_env!("A0_STATS_REPORT"),
        Jason.encode!(%{
          scope: "isolated protocol; no GraphQL Gate or production Receipt",
          rows: rows
        }) <> "\n"
      )
    end)
  end

  defp drain(t, batch) do
    if Stats.pending(t) > 0 do
      assert {:ok, _} = Stats.publish(t, batch)
      drain(t, batch)
    end
  end
end
