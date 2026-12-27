defmodule GroupherServer.Repo.Migrations.AddInboxCommunityVersions do
  @moduledoc "为隔离收件箱扫描保留已核验的社区生命周期版本。"
  use Ecto.Migration

  def up do
    alter table(:inbox_scans, prefix: "messaging") do
      add(:community_versions, :map)
    end
  end

  def down do
    execute("LOCK TABLE messaging.inbox_scans IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.inbox_scans WHERE community_versions IS NOT NULL) THEN
        RAISE EXCEPTION 'inbox scans contain community version evidence';
      END IF;
    END
    $$
    """)

    alter table(:inbox_scans, prefix: "messaging") do
      remove(:community_versions)
    end
  end
end
