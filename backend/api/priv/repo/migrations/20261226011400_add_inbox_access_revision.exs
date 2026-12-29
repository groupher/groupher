defmodule GroupherServer.Repo.Migrations.AddInboxAccessRevision do
  @moduledoc "站内授权修订与成员投影修订独立推进。"
  use Ecto.Migration

  @prefix "messaging"

  def up do
    execute(
      "LOCK TABLE messaging.inbox_scans, messaging.inbox_revisions IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.inbox_scans)
        OR EXISTS (SELECT 1 FROM messaging.inbox_revisions) THEN
        RAISE EXCEPTION 'inbox authority requires empty scan storage';
      END IF;
    END
    $$
    """)

    alter table(:inbox_revisions, prefix: @prefix) do
      add(:access_revision, :bigint, null: false, default: 1)
    end

    create(
      constraint(:inbox_revisions, :inbox_access_revision_positive,
        prefix: @prefix,
        check: "access_revision > 0"
      )
    )
  end

  def down do
    execute(
      "LOCK TABLE messaging.inbox_scans, messaging.inbox_revisions IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.inbox_scans)
        OR EXISTS (SELECT 1 FROM messaging.inbox_revisions) THEN
        RAISE EXCEPTION 'inbox authority is not empty';
      END IF;
    END
    $$
    """)

    drop(constraint(:inbox_revisions, :inbox_access_revision_positive, prefix: @prefix))

    alter table(:inbox_revisions, prefix: @prefix) do
      remove(:access_revision)
    end
  end
end
