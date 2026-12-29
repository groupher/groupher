defmodule InteractionA0.JobsMigration do
  use Ecto.Migration

  def up do
    # DDL 与用途已登记在 A0 05-comparison.md 的 P2 迁移计划。
    execute("CREATE SCHEMA IF NOT EXISTS a0_boundary_jobs")
    flush()
    Oban.Migration.up(prefix: "a0_boundary_jobs")

    alter table(:a0_boundary_publication_events) do
      add(:published_at, :timestamptz, null: false, default: fragment("clock_timestamp()"))
    end

    alter table(:a0_boundary_previews) do
      add(:published_at, :timestamptz)
    end
  end
end

defmodule InteractionA0.Runtime do
  @moduledoc """
  六组完整运行共用的测试进程环境，只允许登记的隔离测试库。

      原 Sandbox Repo -> 普通前台池 20 / 后台池 2 -> 真实提交 -> 恢复原配置
  """
  import Ecto.Query
  alias GroupherServer.Repo
  alias InteractionA0.BackgroundRepo
  @jobs_prefix "a0_boundary_jobs"

  def jobs_prefix, do: @jobs_prefix

  def prepare do
    target = Application.fetch_env!(:groupher_server, :managed_database_target)
    original = Application.fetch_env!(:groupher_server, Repo)
    cfg = Repo.config()

    unless cfg[:database] == target[:database] and String.ends_with?(cfg[:database], "_test"),
      do: raise("requires this checkout's managed isolated test database")

    bg =
      Keyword.merge(cfg,
        pool: DBConnection.ConnectionPool,
        pool_size: 2,
        telemetry_prefix: [:interaction_a0, :background_repo]
      )

    Application.put_env(:groupher_server, BackgroundRepo, bg)
    {:ok, _} = Supervisor.start_child(GroupherServer.Supervisor, {BackgroundRepo, bg})
    :ok = Supervisor.terminate_child(GroupherServer.Supervisor, Repo)
    :ok = Supervisor.delete_child(GroupherServer.Supervisor, Repo)
    {:ok, :closed} = await_pool_shutdown()
    normal = Keyword.merge(cfg, pool: DBConnection.ConnectionPool, pool_size: 20)
    Application.put_env(:groupher_server, Repo, normal)
    {:ok, _} = Supervisor.start_child(GroupherServer.Supervisor, {Repo, normal})

    unless Ecto.Adapter.lookup_meta(Repo).opts[:pool] == DBConnection.ConnectionPool,
      do: raise("foreground Repo must use actual ordinary connections")

    Ecto.Migrator.up(Repo, 20_991_218_000_004, InteractionA0.BoundaryMigration, log: false)
    Ecto.Migrator.up(Repo, 20_991_218_000_005, InteractionA0.BackgroundMigration, log: false)
    Ecto.Migrator.up(Repo, 20_991_218_000_007, InteractionA0.JobsMigration, log: false)

    Ecto.Migrator.up(Repo, 20_991_219_000_011, InteractionA0.ConsumerProgressMigration,
      log: false
    )

    Ecto.Migrator.up(Repo, 20_991_219_000_014, InteractionA0.ConsumerFailureMetricsMigration,
      log: false
    )

    {:ok, %{original: original}}
  end

  def restore(%{original: original}) do
    :ok = Supervisor.terminate_child(GroupherServer.Supervisor, Repo)
    :ok = Supervisor.delete_child(GroupherServer.Supervisor, Repo)
    {:ok, :closed} = await_pool_shutdown()
    Application.put_env(:groupher_server, Repo, original)
    {:ok, _} = Supervisor.start_child(GroupherServer.Supervisor, {Repo, original})
    :ok = Supervisor.terminate_child(GroupherServer.Supervisor, BackgroundRepo)
    :ok = Supervisor.delete_child(GroupherServer.Supervisor, BackgroundRepo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, :manual)
    Application.delete_env(:groupher_server, BackgroundRepo)
    {:ok, :restored}
  end

  def await_pool_shutdown(deadline \\ System.monotonic_time(:millisecond) + 5000) do
    count =
      BackgroundRepo.aggregate(
        from(a in "pg_stat_activity",
          where:
            a.datname == fragment("current_database()") and a.backend_type == "client backend"
        ),
        :count
      )

    if count > 2 do
      if System.monotonic_time(:millisecond) >= deadline, do: raise("old Repo connections remain")
      Process.sleep(20)
      await_pool_shutdown(deadline)
    else
      {:ok, :closed}
    end
  end
end
