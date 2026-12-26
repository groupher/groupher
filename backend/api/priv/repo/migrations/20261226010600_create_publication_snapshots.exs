defmodule GroupherServer.Repo.Migrations.CreatePublicationSnapshots do
  @moduledoc """
  独立保存首发通知快照及原名单。来源事件与业务发生分别核对。
  """
  use Ecto.Migration

  @prefix "messaging"

  def up do
    create table(:publication_snapshots, prefix: @prefix, primary_key: false) do
      add(:event_id, :uuid, primary_key: true)
      add(:occurrence_ref, :text, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:community_id, :bigint, null: false)
      add(:article_id, :uuid, null: false)
      add(:thread, :string, size: 16, null: false)
      add(:author_id, :bigint, null: false)
      add(:author_snapshot, :map)
      add(:title, :text)
      add(:occurred_at, :timestamptz, null: false)
      add(:redacted_at, :timestamptz)
      add(:retain_until, :timestamptz)
      timestamps()
    end

    create(
      constraint(:publication_snapshots, :publication_snapshots_state_check,
        prefix: @prefix,
        check: """
        community_id > 0 AND author_id > 0 AND thread IN ('post','blog','changelog','doc')
        AND occurrence_ref ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        AND ((redacted_at IS NULL AND title IS NOT NULL AND author_snapshot IS NOT NULL
              AND jsonb_typeof(author_snapshot) = 'object')
          OR (redacted_at IS NOT NULL AND title IS NULL AND author_snapshot IS NULL))
        """
      )
    )

    create(
      unique_index(:publication_snapshots, [:community_id, :occurrence_ref], prefix: @prefix)
    )

    create(unique_index(:publication_snapshots, [:community_id, :article_id], prefix: @prefix))

    create(
      unique_index(:publication_snapshots, [:event_id, :community_id, :occurrence_ref],
        name: :publication_snapshot_source_index,
        prefix: @prefix
      )
    )

    create(index(:publication_snapshots, [:author_id, :event_id], prefix: @prefix))

    create table(:publication_recipients, prefix: @prefix, primary_key: false) do
      add(
        :event_id,
        references(:publication_snapshots,
          column: :event_id,
          type: :uuid,
          prefix: @prefix,
          with: [community_id: :community_id, occurrence_ref: :occurrence_ref],
          on_delete: :restrict
        ),
        primary_key: true
      )

      add(
        :recipient_id,
        references(:users, prefix: "accounts", type: :bigint, on_delete: :restrict),
        primary_key: true
      )

      add(:community_id, :bigint, null: false)
      add(:scope_type, :string, size: 16, null: false)
      add(:occurrence_type, :string, size: 32, null: false)
      add(:occurrence_ref, :text, null: false)
      timestamps()
    end

    create(
      constraint(:publication_recipients, :publication_recipients_scope_check,
        prefix: @prefix,
        check: "scope_type = 'community' AND occurrence_type = 'publication'"
      )
    )

    execute("""
    ALTER TABLE messaging.publication_recipients
      ADD CONSTRAINT publication_recipients_notice_fkey
      FOREIGN KEY (recipient_id, scope_type, community_id, occurrence_type, occurrence_ref)
      REFERENCES messaging.notice_facts (recipient_id, scope_type, scope_ref, occurrence_type, occurrence_ref)
      ON DELETE RESTRICT
    """)

    create(index(:publication_recipients, [:recipient_id, :event_id], prefix: @prefix))
  end

  def down do
    execute(
      "LOCK TABLE messaging.publication_recipients, messaging.publication_snapshots IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.publication_snapshots) THEN
        RAISE EXCEPTION 'publication snapshots are not empty';
      END IF;
    END
    $$
    """)

    drop(table(:publication_recipients, prefix: @prefix))
    drop(table(:publication_snapshots, prefix: @prefix))
  end
end
