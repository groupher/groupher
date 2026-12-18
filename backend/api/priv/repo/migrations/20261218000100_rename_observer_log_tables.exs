defmodule GroupherServer.Repo.Migrations.RenameObserverLogTables do
  use Ecto.Migration

  def change do
    for suffix <- ["events", "read_audits"] do
      old = "diagnostic_#{suffix}"
      new = "log_#{suffix}"
      rename(table(old, prefix: "observer"), to: table(new, prefix: "observer"))

      # PostgreSQL 在重命名主键约束时同步更新主键索引。
      rename_constraint(new, "logger_#{suffix}_pkey", "#{new}_pkey")
      rename_constraint(new, "logger_#{suffix}_community_id_fkey", "#{new}_community_id_fkey")
      rename_constraint(new, "#{old}_environment_required", "#{new}_environment_required")

      for fields <- ["occurred_at_event_id", "community_id_occurred_at_event_id"] do
        rename_index("logger_#{suffix}_#{fields}_index", "#{new}_#{fields}_index")
      end
    end

    rename_index(
      "logger_events_community_id_job_id_attempt_index",
      "log_events_community_id_job_id_attempt_index"
    )

    # 三个历史索引名已被 PostgreSQL 截断到 63 字节，回滚时恢复原名。
    rename_index(
      "logger_events_community_id_http_request_id_occurred_at_event_id",
      "log_events_community_request_time_index"
    )

    rename_index(
      "logger_events_community_id_initiator_key_occurred_at_event_id_i",
      "log_events_community_initiator_time_index"
    )

    rename_index(
      "logger_events_community_id_operation_ref_occurred_at_event_id_i",
      "log_events_community_operation_time_index"
    )
  end

  defp rename_constraint(table, old, new) do
    execute(
      "ALTER TABLE observer.#{table} RENAME CONSTRAINT #{old} TO #{new}",
      "ALTER TABLE observer.#{table} RENAME CONSTRAINT #{new} TO #{old}"
    )
  end

  defp rename_index(old, new) do
    execute(
      "ALTER INDEX observer.#{old} RENAME TO #{new}",
      "ALTER INDEX observer.#{new} RENAME TO #{old}"
    )
  end
end
