Code.require_file("../../../../../scripts/experiments/interaction-a0/outbox.exs", __DIR__)

defmodule InteractionA0.OutboxTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias InteractionA0.QueueRepo, as: Repo
  alias InteractionA0.Outbox
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 180_000

  setup_all do
    cfg = GroupherServer.Repo.config()
    assert cfg[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    config = Keyword.merge(cfg, pool: DBConnection.ConnectionPool, pool_size: 6)
    Application.put_env(:groupher_server, Repo, config)
    on_exit(fn -> Application.delete_env(:groupher_server, Repo) end)
    start_supervised!({Repo, config})
    Ecto.Migrator.up(Repo, 20_991_218_000_002, InteractionA0.OutboxMigration, log: false)

    start_supervised!(
      {Oban,
       name: :interaction_a0_oban,
       repo: Repo,
       queues: [a0_protocol: 2],
       plugins: false,
       testing: :disabled}
    )

    :ok
  end

  defp run_id, do: System.system_time(:microsecond)

  test "claim append fence rollback failure and directed replay" do
    run = run_id()
    Outbox.request(run, "preview", 1)
    {:ok, old} = Outbox.claim(run, "preview")
    Outbox.request(run, "preview", 1)
    Outbox.request(run, "preview", 1)
    assert {:ok, 1} = Outbox.confirm(old)
    assert Outbox.pending(run) == 1
    {:ok, newer} = Outbox.claim(run, "preview")
    assert newer.covered == 3
    assert {:error, :stale} = Outbox.confirm(old)
    assert {:error, :injected_failure} = Outbox.confirm(newer, rollback: true)
    Outbox.fail(newer)
    Outbox.request(run, "preview", 1)
    assert {:ok, nil} = Outbox.claim(run, "preview")
    Outbox.retry(newer.id)
    {:ok, replay} = Outbox.claim(run, "preview")
    assert replay.covered == 4
    assert {:ok, 4} = Outbox.confirm(replay)
    assert Outbox.pending(run) == 0
  end

  test "two claimers do not own the same generation and expired owner cannot publish" do
    run = run_id()
    for t <- 1..20, do: Outbox.request(run, "stats", t)

    claims =
      1..20
      |> Task.async_stream(fn _ -> Outbox.claim(run, "stats") end, max_concurrency: 6)
      |> Enum.map(fn {:ok, {:ok, c}} -> c end)

    assert length(Enum.uniq_by(claims, & &1.id)) == 20
    [expired | rest] = claims

    Repo.update_all(from(r in "a0_ready", where: r.id == ^expired.id),
      set: [lease_until: DateTime.add(Outbox.now(), -1)]
    )

    {:ok, replacement} = Outbox.claim(run, "stats")
    assert replacement.token > expired.token
    assert {:error, :stale} = Outbox.confirm(expired)
    for c <- [replacement | rest], do: assert({:ok, _} = Outbox.confirm(c))
    assert Outbox.pending(run) == 0
  end

  test "real Oban quantity wake and final sparse flush without new input" do
    run = run_id()
    Outbox.request(run, "preview", 1)
    assert {:ok, :idle} = Outbox.dispatch(run, "preview", 500, 2)
    # 真实时间触发；轮询仅由测试驱动，尚非崩溃自愈扫描器。
    await(
      fn ->
        Outbox.dispatch(run, "preview", 500, 2)
        Outbox.pending(run) == 0
      end,
      10_000
    )

    for t <- 1..10, do: Outbox.request(run, "stats", t)

    results =
      1..2
      |> Task.async_stream(fn _ -> Outbox.dispatch(run, "stats", 10, 2) end)
      |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, {:ok, %Oban.Job{}}}, &1))
    await(fn -> Outbox.pending(run) == 0 end, 10_000)

    jobs =
      Repo.all(
        from(j in Oban.Job,
          where: j.queue == "a0_protocol" and fragment("?->>'run'", j.args) == ^to_string(run),
          select: %{state: j.state, attempt: j.attempt}
        )
      )

    assert Enum.all?(jobs, &(&1.state == "completed"))
  end

  test "scanner flushes final sparse request and restarts without new input" do
    run = run_id()
    started = System.monotonic_time(:millisecond)
    Outbox.request(run, "preview", 1)

    scanner =
      start_supervised!(
        {InteractionA0.OutboxScanner, run: run, consumer: "preview", max_age_ms: 200, poll_ms: 25}
      )

    Process.exit(scanner, :kill)
    # 测试自身不调用 dispatch，监督树恢复扫描器；停止输入也必须结清。
    await(fn -> Outbox.pending(run) == 0 end, 10_000)
    elapsed = System.monotonic_time(:millisecond) - started
    assert elapsed >= 200

    assert Repo.aggregate(
             from(e in "a0_effects",
               join: r in "a0_ready",
               on: r.id == e.ready_id,
               where: r.run_id == ^run
             ),
             :count
           ) == 1

    File.write!(
      System.fetch_env!("A0_OUTBOX_REPORT") <> ".scanner.json",
      Jason.encode!(%{
        flush_ms: elapsed,
        max_age_ms: 200,
        poll_ms: 25,
        injected: "scanner kill followed by supervisor restart",
        effects: 1
      }) <> "\n"
    )
  end

  test "million hot same partition backlog direct rotation versus ready index" do
    run = run_id()
    time = Outbox.now()

    for _ <- 1..100 do
      Repo.insert_all(
        "a0_todos",
        List.duplicate(
          %{run_id: run, consumer: "stats", target_id: 1, done: false, inserted_at: time},
          10_000
        )
      )
    end

    Repo.insert_all("a0_todos", [
      %{run_id: run, consumer: "stats", target_id: 2, done: false, inserted_at: time}
    ])

    Outbox.request(run, "stats", 1)
    Outbox.request(run, "stats", 2)
    direct = Outbox.direct_query(run, "stats", 1)
    ready = Outbox.ready_query(run, "stats")
    assert Repo.one(direct) == 2
    {:ok, hot} = Outbox.claim(run, "stats")
    Outbox.confirm(hot)
    assert Repo.one(ready) == 2

    plans =
      for {name, query} <- [{:direct_rotation, direct}, {:ready_target, ready}] do
        {name, Ecto.Adapters.SQL.explain(Repo, :all, query, analyze: true, buffers: true)}
      end

    File.write!(
      System.fetch_env!("A0_OUTBOX_REPORT"),
      Jason.encode!(%{run: run, hot_rows: 1_000_000, cold_rows: 1, plans: Map.new(plans)}) <> "\n"
    )
  end

  defp await(check, budget) do
    deadline = System.monotonic_time(:millisecond) + budget
    poll(check, deadline)
  end

  defp poll(check, deadline) do
    unless check.() do
      assert System.monotonic_time(:millisecond) < deadline

      receive do
      after
        50 -> :ok
      end

      poll(check, deadline)
    end
  end
end
