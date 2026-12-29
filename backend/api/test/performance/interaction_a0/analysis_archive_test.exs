Code.require_file("../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

defmodule InteractionA0.AnalysisArchiveTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  alias InteractionA0.Analysis, as: A
  @moduletag :performance
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @moduletag timeout: 240_000

  setup_all do
    cfg = GroupherServer.Repo.config()
    assert cfg[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"
    start_supervised!({Repo, Keyword.merge(cfg, pool: DBConnection.ConnectionPool, pool_size: 2)})
    Ecto.Migrator.up(Repo, 20_991_218_000_003, InteractionA0.AnalysisMigration, log: false)
    Ecto.Migrator.up(Repo, 20_991_218_000_006, InteractionA0.AnalysisArchiveMigration, log: false)
    :ok
  end

  test "five-year day/week checkpoints preserve archived hours and late corrections" do
    rows =
      for period <- [24, 168] do
        t = System.system_time(:microsecond)
        hours = 5 * 365 * 24
        A.init(t, 0)
        # 已入账小时夹具；该阶段不作为源事件消费吞吐证据。
        0..(hours - 1)
        |> Enum.chunk_every(5000)
        |> Enum.each(fn chunk ->
          Repo.insert_all(
            "a0_analysis_hours",
            Enum.map(chunk, fn h ->
              %{target_id: t, hour: h, net: 1, adds: 1, removes: 0}
            end)
          )
        end)

        cutoffs = Enum.to_list(period..hours//period)
        cutoffs = if List.last(cutoffs) == hours, do: cutoffs, else: cutoffs ++ [hours]
        checkpoint_started = System.monotonic_time(:microsecond)
        for cutoff <- cutoffs, do: assert({:ok, ^cutoff} = A.checkpoint(t, cutoff))
        checkpoint_us = System.monotonic_time(:microsecond) - checkpoint_started
        before = payload_bytes(t)
        queries_before = reads(t, hours)

        archive_started = System.monotonic_time(:microsecond)
        archived = archive_all(t, hours - 168, 0)
        archive_us = System.monotonic_time(:microsecond) - archive_started
        assert archived == hours - 168
        assert archive_all(t, hours - 168, 0) == 0
        queries_after = reads(t, hours)
        after_archive = payload_bytes(t)

        plan =
          Ecto.Adapters.SQL.explain(Repo, :all, A.hour_values(t, hours - 24, hours),
            analyze: true,
            buffers: true,
            format: :map
          )

        # 归档期间迟到写入必须先入账、修正所有后续检查点，再重新归档。
        assert {:ok, 1} = A.append(t, 1, 1)
        assert {:error, :incomplete_range} = A.archive(t, hours - 168)
        assert {:ok, 1} = A.consume(t, 500)
        assert {:error, :incomplete_range} = A.archive(t, hours - 168)
        correction_started = System.monotonic_time(:microsecond)
        repaired = repair_all(t, hours, 0)
        correction_us = System.monotonic_time(:microsecond) - correction_started
        assert repaired >= div(hours, 168)
        assert {:ok, %{status: :complete, value: 43_801}} = A.read(t, hours)
        assert {:ok, 1} = A.archive(t, hours - 168)
        assert {:ok, %{status: :complete, value: 3}} = A.read(t, 2)

        for cutoff <- [25, 169, 8761, hours - 1] do
          expected = cutoff + 1
          assert {:ok, %{status: :complete, value: ^expected}} = A.read(t, cutoff)
        end

        %{
          period_hours: period,
          input_hours: hours,
          checkpoint_count: length(cutoffs),
          checkpoint_us: checkpoint_us,
          archive_us: archive_us,
          archived_hours: archived,
          before_payload_bytes: before,
          after_payload_bytes: after_archive,
          reads_before: queries_before,
          reads_after: queries_after,
          correction_segments: repaired,
          correction_us: correction_us,
          final_count: hours + 1,
          tail_query_plan: plan
        }
      end

    File.write!(
      System.fetch_env!("A0_ANALYSIS_ARCHIVE_REPORT"),
      Jason.encode!(%{
        scope:
          "five-year hourly aggregate fixture, real PostgreSQL checkpoints/archive/late correction; not five-year raw events or production archive tier",
        byte_scope:
          "pg_column_size of selected payload fields; excludes heap headers, dead tuples, page slack and indexes",
        rows: rows
      }) <> "\n"
    )
  end

  defp archive_all(t, cutoff, total) do
    assert {:ok, n} = A.archive(t, cutoff)
    if n == 0, do: total, else: archive_all(t, cutoff, total + n)
  end

  defp repair_all(t, last, count) do
    assert {:ok, cutoff} = A.next_cutoff(t, last)
    assert {:ok, _} = A.checkpoint(t, cutoff)
    if cutoff == last, do: count + 1, else: repair_all(t, last, count + 1)
  end

  defp payload_bytes(t) do
    Map.new(
      ["a0_analysis_hours", "a0_analysis_archived_hours", "a0_analysis_checkpoints"],
      fn table ->
        query =
          if table == "a0_analysis_checkpoints" do
            from(x in table,
              where: x.target_id == ^t,
              select:
                type(
                  sum(
                    fragment(
                      "pg_column_size(ROW(?, ?, ?, ?))",
                      x.target_id,
                      x.cutoff,
                      x.total,
                      x.generation
                    )
                  ),
                  :integer
                )
            )
          else
            from(x in table,
              where: x.target_id == ^t,
              select:
                type(
                  sum(
                    fragment(
                      "pg_column_size(ROW(?, ?, ?, ?, ?))",
                      x.target_id,
                      x.hour,
                      x.net,
                      x.adds,
                      x.removes
                    )
                  ),
                  :integer
                )
            )
          end

        bytes = Repo.one(query) || 0
        {table, bytes}
      end
    )
  end

  defp reads(t, hours) do
    for cutoff <- [2, 25, 169, 8761, hours - 1, hours], _ <- 1..3 do
      started = System.monotonic_time(:microsecond)
      assert {:ok, %{status: :complete, value: ^cutoff}} = A.read(t, cutoff)
      %{cutoff: cutoff, elapsed_us: System.monotonic_time(:microsecond) - started}
    end
  end
end
