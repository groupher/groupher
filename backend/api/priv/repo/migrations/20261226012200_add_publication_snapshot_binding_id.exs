defmodule GroupherServer.Repo.Migrations.AddPublicationSnapshotBindingId do
  @moduledoc "管理员首发只认原逻辑绑定实例。"
  use Ecto.Migration

  def up do
    guard_empty()

    alter table(:publication_snapshots, prefix: "messaging") do
      add(:binding_instance_id, :bigint, null: false)
    end

    create(
      constraint(:publication_snapshots, :publication_binding_instance_positive,
        prefix: "messaging",
        check: "binding_instance_id > 0"
      )
    )
  end

  def down do
    guard_empty()

    drop(
      constraint(:publication_snapshots, :publication_binding_instance_positive,
        prefix: "messaging"
      )
    )

    alter table(:publication_snapshots, prefix: "messaging") do
      remove(:binding_instance_id)
    end
  end

  defp guard_empty do
    execute("LOCK TABLE messaging.publication_snapshots IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.publication_snapshots) THEN
        RAISE EXCEPTION 'publication snapshots must be empty';
      END IF;
    END
    $$
    """)
  end
end
