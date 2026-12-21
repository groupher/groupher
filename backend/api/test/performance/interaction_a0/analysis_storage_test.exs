Code.require_file("../../../../../scripts/experiments/interaction-a0/analysis.exs", __DIR__)

Code.require_file(
  "../../../../../scripts/experiments/interaction-a0/analysis-storage.exs",
  __DIR__
)

defmodule InteractionA0.AnalysisStorageTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias InteractionA0.AnalysisRepo, as: Repo
  alias InteractionA0.Analysis, as: A
  alias InteractionA0.AnalysisStorage, as: Cost
  @moduletag :performance
  @moduletag skip:
               System.get_env("TEST_REF_ISOLATED") != "1" or
                 System.get_env("A0_ANALYSIS_STORAGE") != "1"
  @moduletag timeout: 180_000

  setup_all do
    cfg = GroupherServer.Repo.config()
    assert cfg[:database] == "groupher_groupher_d6af7f10_d6af7f107ce11860_test"

    start_supervised!(
      {Repo,
       Keyword.merge(cfg,
         pool: DBConnection.ConnectionPool,
         pool_size: 2,
         telemetry_prefix: [:interaction_a0, :analysis_storage]
       )}
    )

    Ecto.Migrator.up(Repo, 20_991_218_000_003, InteractionA0.AnalysisMigration, log: false)
    Ecto.Migrator.up(Repo, 20_991_218_000_006, InteractionA0.AnalysisArchiveMigration, log: false)
    :ok
  end

  test "physical five year hourly archive allocation and actual checkpoint/query work" do
    # 物理尺寸不能归因到同表混放的多个夹具；要求三张测量表为空。
    for table <- ~w(a0_analysis_hours a0_analysis_archived_hours a0_analysis_checkpoints),
        do: assert(Repo.aggregate(from(x in table), :count) == 0)

    target = System.system_time(:microsecond)
    hours = 43_800
    empty = Cost.snapshot()
    A.init(target, 0)

    0..(hours - 1)
    |> Enum.chunk_every(5000)
    |> Enum.each(fn batch ->
      Repo.insert_all(
        "a0_analysis_hours",
        Enum.map(batch, &%{target_id: target, hour: &1, net: 1, adds: 1, removes: 0})
      )
    end)

    materialized = Cost.snapshot()
    cutoffs = Enum.to_list(168..hours//168) ++ [hours]

    {_, checkpoints} =
      Cost.measure(:weekly_checkpoints, fn ->
        for cutoff <- cutoffs, do: assert({:ok, ^cutoff} = A.checkpoint(target, cutoff))
      end)

    {reads_before, query_before} = Cost.measure(:reads_before, fn -> reads(target, hours) end)

    {archived, archive} =
      Cost.measure(:archive_move, fn -> archive_all(target, hours - 168, 0) end)

    assert archived == 43_632

    assert Repo.aggregate(from(h in "a0_analysis_hours", where: h.target_id == ^target), :count) ==
             168

    assert Repo.aggregate(
             from(h in "a0_analysis_archived_hours", where: h.target_id == ^target),
             :count
           ) == archived

    {reads_after, query_after} = Cost.measure(:reads_after, fn -> reads(target, hours) end)

    plan =
      Ecto.Adapters.SQL.explain(Repo, :all, A.hour_values(target, hours - 24, hours),
        analyze: true,
        buffers: true,
        format: :map
      )

    assert archive.sql_count > 0
    assert Enum.any?(archive.queries, &(&1.verb == "DELETE" and &1.modified_rows == archived))

    File.write!(
      System.fetch_env!("A0_ANALYSIS_STORAGE_REPORT"),
      Jason.encode!(%{
        scope: "43800已聚合小时，261个周检查点，留168小时热区；不是五年原事件或压缩归档服务",
        empty: empty,
        materialized: materialized,
        checkpoint_count: length(cutoffs),
        phases: [checkpoints, query_before, archive, query_after],
        archived_hours: archived,
        reads_before: reads_before,
        reads_after: reads_after,
        tail_plan: plan,
        limitations: [
          "物理分配含索引/TOAST/空闲与死空间；无VACUUM FULL或压缩",
          "CPU按本测试库稳定backend采样，含采集器CPU；每PID10ms分辨率",
          "SQL不含前后快照探针；query/queue时长是SQL和，不是连接持有时长",
          "集群WAL含其他服务，不能归因本实验；未采集的连接占用为null"
        ],
        connection_occupancy_us: nil
      }) <> "\n"
    )
  end

  defp reads(target, hours) do
    for cutoff <- [2, 25, 169, 8761, hours - 1, hours], _ <- 1..3 do
      started = System.monotonic_time(:microsecond)
      assert {:ok, %{status: :complete, value: ^cutoff}} = A.read(target, cutoff)
      %{cutoff: cutoff, elapsed_us: System.monotonic_time(:microsecond) - started}
    end
  end

  defp archive_all(target, cutoff, total) do
    assert {:ok, n} = A.archive(target, cutoff)
    if n == 0, do: total, else: archive_all(target, cutoff, total + n)
  end
end
