Code.require_file("../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

defmodule InteractionA0.AnalysisTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  alias InteractionA0.Analysis, as: A
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 180_000

  setup_all do
    cfg = GroupherServer.Repo.config()
    assert cfg[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    start_supervised!({Repo, Keyword.merge(cfg, pool: DBConnection.ConnectionPool, pool_size: 6)})
    Ecto.Migrator.up(Repo, 20_991_218_000_003, InteractionA0.AnalysisMigration, log: false)
    Ecto.Migrator.up(Repo, 20_991_218_000_006, InteractionA0.AnalysisArchiveMigration, log: false)
    :ok
  end

  defp target, do: System.system_time(:microsecond)

  test "first checkpoint late event invalidates old generation while today continues" do
    t = target()
    A.init(t, 0, 100)
    {:ok, claim} = A.begin_checkpoint(t, 24)
    old = A.compute(claim)
    assert old.total == 100
    A.append(t, 23, 1)
    A.consume(t, 100)
    assert {:ok, %{status: :partial, value: nil}} = A.read(t, 24)
    A.append(t, 25, 1)
    A.consume(t, 100)
    assert {:error, :stale_generation} = A.publish(old)
    {:ok, new} = A.begin_checkpoint(t, 24)
    A.append(t, 26, 1)
    A.consume(t, 100)
    assert {:ok, 101} = new |> A.compute() |> A.publish()
    assert {:ok, %{status: :complete, value: 101}} = A.read(t, 24)
    assert {:ok, %{status: :complete, value: 103}} = A.read(t, 27)
  end

  test "cross day and week correction invalidates every later checkpoint" do
    t = target()
    A.init(t, 0)
    id = Ecto.UUID.generate()
    assert {:ok, 1} = A.append(t, 1, 1, id)
    assert {:ok, 0} = A.append(t, 1, 1, id)
    assert {:error, :event_conflict} = A.append(t, 2, 1, id)
    A.consume(t, 100)
    assert {:ok, 1} = A.checkpoint(t, 24)
    assert {:ok, 1} = A.checkpoint(t, 168)
    A.append(t, 2, 1)
    assert {:ok, %{status: :partial}} = A.read(t, 168)
    A.consume(t, 100)
    assert {:ok, 2} = A.checkpoint(t, 24)
    assert {:ok, %{status: :complete, value: 2}} = A.read(t, 24)
    assert {:ok, %{status: :partial, value: nil}} = A.read(t, 168)
    assert {:ok, 2} = A.checkpoint(t, 168)
    assert {:ok, %{status: :complete, value: 2}} = A.read(t, 168)
    assert {:error, :unbounded_segment} = A.begin_checkpoint(t, 337)
    assert {:error, :outside_coverage} = A.append(t, -1, 1)
    assert {:ok, %{status: :unknown, value: nil}} = A.read(t, -1)
  end

  test "hour boundaries add remove and zero activity preserve semantics" do
    t = target()
    h = A.hour(~U[2026-12-17 00:00:00Z])
    A.init(t, h)
    A.append(t, h, 1)
    A.append(t, h, -1)
    A.append(t, h + 1, 1)
    A.consume(t, 100)

    assert Repo.one(
             from(x in "a0_analysis_hours",
               where: x.target_id == ^t and x.hour == ^h,
               select: %{net: x.net, adds: x.adds, removes: x.removes}
             )
           ) == %{net: 0, adds: 1, removes: 1}

    assert {:ok, 0} = A.checkpoint(t, h + 1)
    assert {:ok, %{status: :complete, value: 0}} = A.read(t, h + 1)
    assert {:ok, %{status: :complete, value: 1}} = A.read(t, h + 24)
  end

  test "one hour paused input recovery immediate versus merged checkpoint work" do
    rows =
      for strategy <- [:immediate, :merged], period <- [24, 168] do
        t = target()
        A.init(t, 0)
        for i <- 1..600, do: A.append(t, rem(i, 24), if(rem(i, 5) == 0, do: -1, else: 1))
        started = System.monotonic_time(:microsecond)
        assert {:ok, %{status: :partial}} = A.read(t, period)

        {calculations, discarded} =
          Enum.reduce(1..12, {0, 0}, fn _, {n, d} ->
            # 每批恢复昨天 50 条，今天持续产生新数据。
            old =
              if strategy == :immediate do
                {:ok, claim} = A.begin_checkpoint(t, period)
                A.compute(claim)
              end

            A.consume(t, 50)
            A.append(t, 169, 1)

            if strategy == :immediate do
              result = A.publish(old)
              {n + 1, d + if(match?({:error, :stale_generation}, result), do: 1, else: 0)}
            else
              {n, d}
            end
          end)

        # 合并策略仅在输入积压清空后开始一次计算；这是实验对照，尚无自动调度器。
        A.consume(t, 1000)
        assert {:ok, 360} = A.checkpoint(t, period)
        assert {:ok, %{status: :complete, value: 360}} = A.read(t, period)

        %{
          strategy: strategy,
          period_hours: period,
          events: 612,
          calculations: calculations + 1,
          discarded: discarded,
          recovery_us: System.monotonic_time(:microsecond) - started,
          final_total: 360
        }
      end

    File.write!(
      System.fetch_env!("A0_ANALYSIS_REPORT"),
      Jason.encode!(%{
        scope:
          "logical one-hour pause fixture, not wall-clock hour; no automatic recovery scheduler",
        rows: rows
      }) <> "\n"
    )
  end

  test "automatic bounded recovery resumes after crash and repairs late history while today continues" do
    t = target()
    A.init(t, 0)
    for i <- 1..1200, do: A.append(t, rem(i, 720), 1)
    opts = [name: :a0_analysis_recovery_test, target: t, cutoff: 720, batch: 50, max_defer_ms: 80]
    pid = start_supervised!({InteractionA0.AnalysisRecovery, opts})
    Process.exit(pid, :kill)

    assert eventually(fn ->
             {:ok, p} = A.recovery_status(t)
             p.published_until == 720 and A.pending(t) == 0
           end)

    assert {:ok, %{status: :complete, value: 1200}} = A.read(t, 720)

    # 今天的独立生产者持续写入；恢复器自己消费并修复昨天及更早历史。
    writer =
      Task.async(fn ->
        for _ <- 1..50 do
          assert {:ok, 1} = A.append(t, 721, 1)
          Process.sleep(5)
        end
      end)

    assert {:ok, 1} = A.append(t, 1, 1)
    assert {:ok, %{status: :partial, value: nil}} = A.read(t, 720)
    assert eventually(fn -> A.read(t, 720) == {:ok, %{status: :complete, value: 1201}} end)
    Task.await(writer)
    assert eventually(fn -> A.pending(t) == 0 end)
    assert {:ok, %{status: :complete, value: 1251}} = A.read(t, 722)

    metrics = InteractionA0.AnalysisRecovery.metrics(:a0_analysis_recovery_test)
    assert Enum.all?(metrics.intervals, fn %{first: first, last: last} -> last - first <= 168 end)

    assert Enum.any?(metrics.intervals, fn %{first: first, last: last} ->
             first >= 168 and last > first
           end)

    File.write!(System.fetch_env!("A0_ANALYSIS_AUTO_REPORT"), Jason.encode!(metrics) <> "\n")
  end

  test "automatic generation conflicts back off from failed publication time with a finite cap" do
    t = target()
    assert {1, nil} = A.init(t, 0)
    assert {:ok, 1} = A.append(t, 1, 1)
    parent = self()

    hook = fn _ ->
      send(parent, {:before_publish, self()})

      receive do
        :publish -> :ok
      after
        5000 -> raise "controlled Analysis publication was not released"
      end
    end

    pid =
      start_supervised!(
        {InteractionA0.AnalysisRecovery,
         target: t,
         cutoff: 24,
         strategy: :immediate,
         poll_ms: 1,
         base_backoff_ms: 20,
         max_backoff_ms: 200,
         before_publish: hook}
      )

    for round <- 1..6 do
      assert_receive {:before_publish, ^pid}, 2000
      # 故意让第一轮计算超过基础退避；从 tick 起点计算会跳过实际等待。
      if round == 1, do: Process.sleep(30)
      assert {:ok, 1} = A.append(t, 1, 1)
      assert {:ok, 1} = A.consume(t, 10)
      send(pid, :publish)
    end

    assert_receive {:before_publish, ^pid}, 2000
    send(pid, :publish)
    assert eventually(fn -> A.read(t, 24) == {:ok, %{status: :complete, value: 7}} end)
    metrics = InteractionA0.AnalysisRecovery.metrics(pid)
    attempts = Enum.reverse(metrics.attempts)
    assert metrics.discarded == 6
    assert metrics.calculations == 7
    assert Enum.map(Enum.take(attempts, 6), & &1.backoff_ms) == [20, 40, 80, 160, 200, 200]

    waits =
      Enum.zip(Enum.take(attempts, 6), Enum.drop(attempts, 1))
      |> Enum.map(fn {failed, following} ->
        observed = following.started_at_ms - failed.finished_at_ms
        assert observed >= failed.backoff_ms
        %{requested_ms: failed.backoff_ms, observed_ms: observed}
      end)

    assert List.last(attempts).result == :published
    stop_supervised!(InteractionA0.AnalysisRecovery)

    File.write!(
      System.fetch_env!("A0_ANALYSIS_BACKOFF_REPORT"),
      Jason.encode!(%{
        events: 7,
        final_total: 7,
        attempts: attempts,
        waits: waits,
        scope:
          "real automatic recovery with controlled pre-publication generation conflicts; not a production conflict rate"
      }) <> "\n"
    )
  end

  defp eventually(fun, attempts \\ 500)
  defp eventually(_, 0), do: false

  defp eventually(fun, attempts) do
    if fun.() do
      true
    else
      Process.sleep(10)
      eventually(fun, attempts - 1)
    end
  end
end
