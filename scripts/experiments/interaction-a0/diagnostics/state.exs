defmodule InteractionA0.Diagnostics.State do
  @moduledoc "只在输入计时前后采集本库及VM状态；不把共享集群计数归因给单个请求。"
  import Ecto.Query
  alias InteractionA0.BackgroundRepo

  def snapshot do
    database =
      BackgroundRepo.one(
        from(d in "pg_stat_database",
          where: d.datname == fragment("current_database()"),
          select:
            map(d, [
              :datname,
              :numbackends,
              :xact_commit,
              :xact_rollback,
              :blks_read,
              :blks_hit,
              :temp_files,
              :deadlocks,
              :blk_read_time,
              :blk_write_time
            ])
        )
      )

    writer =
      BackgroundRepo.one(
        from(w in "pg_stat_bgwriter",
          select:
            map(w, [
              :checkpoints_timed,
              :checkpoints_req,
              :checkpoint_write_time,
              :checkpoint_sync_time,
              :buffers_checkpoint,
              :buffers_clean,
              :buffers_backend
            ])
        )
      )

    tables =
      BackgroundRepo.all(
        from(t in "pg_stat_user_tables",
          where:
            t.relname in [
              "users",
              "articles",
              "article_upvotes",
              "command_receipts",
              "post_reaction_infos",
              "outbox_events",
              "analysis_metric_events"
            ],
          select:
            map(t, [
              :schemaname,
              :relname,
              :n_live_tup,
              :n_dead_tup,
              :seq_scan,
              :idx_scan,
              :autovacuum_count,
              :autoanalyze_count
            ])
        )
      )

    %{
      at_utc: DateTime.utc_now(),
      beam_pid: :os.getpid() |> to_string(),
      schedulers_online: :erlang.system_info(:schedulers_online),
      run_queue: :erlang.statistics(:run_queue),
      runtime_ms: :erlang.statistics(:runtime) |> elem(0),
      vm_reductions: :erlang.statistics(:reductions) |> elem(0),
      garbage_collection: :erlang.statistics(:garbage_collection) |> Tuple.to_list(),
      memory: Map.new(:erlang.memory()),
      database: database,
      writer_shared_cluster: writer,
      tables: tables,
      precision:
        "pg_stat counts may lag; cluster writer is shared; VM counts include fixture/background"
    }
  end
end
