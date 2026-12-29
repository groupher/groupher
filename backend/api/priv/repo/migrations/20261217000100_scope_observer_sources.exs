defmodule GroupherServer.Repo.Migrations.ScopeObserverSources do
  use Ecto.Migration

  def up do
    alter table(:diagnostic_read_audits, prefix: "observer") do
      modify(:community_id, :bigint, null: true)
    end

    alter table(:mcp_calls, prefix: "observer") do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :nilify_all))
    end

    create(index(:mcp_calls, [:community_id, :occurred_at, :call_id], prefix: "observer"))

    execute("UPDATE observer.findings SET source = 'logs' WHERE source = 'community'")
  end

  def down do
    execute("UPDATE observer.findings SET source = 'community' WHERE source = 'logs'")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM observer.diagnostic_read_audits WHERE community_id IS NULL) THEN
        RAISE EXCEPTION 'Platform read audits cannot fit the old schema. Restore the pre-upgrade backup.';
      END IF;
    END
    $$
    """)

    alter table(:diagnostic_read_audits, prefix: "observer") do
      modify(:community_id, :bigint, null: false)
    end

    alter table(:mcp_calls, prefix: "observer") do
      remove(:community_id)
    end
  end
end
