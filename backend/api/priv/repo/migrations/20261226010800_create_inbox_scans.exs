defmodule GroupherServer.Repo.Migrations.CreateInboxScans do
  @moduledoc "MSG3 按授权和事实修订隔离的有界重建。"
  use Ecto.Migration

  @prefix "messaging"

  def up do
    create table(:inbox_revisions, prefix: @prefix, primary_key: false) do
      add(
        :recipient_id,
        references(:users, type: :bigint, prefix: "accounts", on_delete: :restrict),
        primary_key: true
      )

      add(:revision, :bigint, null: false, default: 1)
      timestamps()
    end

    create(
      constraint(:inbox_revisions, :inbox_revisions_positive,
        prefix: @prefix,
        check: "revision > 0"
      )
    )

    create(
      unique_index(:messages, [:id, :recipient_id],
        prefix: @prefix,
        name: :messages_scan_owner_index
      )
    )

    create(
      unique_index(:message_members, [:id, :message_id, :notice_id, :recipient_id],
        prefix: @prefix,
        name: :message_members_scan_anchor_index
      )
    )

    create(
      index(:message_members, [:recipient_id, :id],
        prefix: @prefix,
        where: "active",
        name: :message_members_scan_index
      )
    )

    create table(:inbox_scans, prefix: @prefix, primary_key: false) do
      add(:id, :uuid, primary_key: true)

      add(
        :recipient_id,
        references(:users, type: :bigint, prefix: "accounts", on_delete: :restrict),
        null: false
      )

      add(:stream, :string, size: 16, null: false)
      add(:access_revision, :bigint, null: false)
      add(:source_revision, :bigint, null: false)
      add(:member_high_water, :bigint, null: false)
      add(:after_member_id, :bigint, null: false, default: 0)
      add(:full_coverage, :boolean, null: false, default: false)
      add(:state, :string, size: 16, null: false)
      add(:expires_at, :timestamptz, null: false)
      timestamps()
    end

    create(
      constraint(:inbox_scans, :inbox_scans_state_check,
        prefix: @prefix,
        check: """
          stream IN ('mention', 'notification') AND state IN ('scanning', 'ready', 'reading', 'invalid')
          AND access_revision > 0 AND source_revision > 0 AND after_member_id >= 0 AND member_high_water >= after_member_id
          AND (state NOT IN ('ready', 'reading') OR after_member_id = member_high_water)
          AND (state <> 'reading' OR full_coverage)
        """
      )
    )

    create(
      unique_index(:inbox_scans, [:recipient_id, :stream],
        prefix: @prefix,
        name: :inbox_scans_live_index,
        where: "state IN ('scanning', 'ready', 'reading')"
      )
    )

    create(unique_index(:inbox_scans, [:id, :recipient_id], prefix: @prefix))
    create(index(:inbox_scans, [:recipient_id, :state, :expires_at], prefix: @prefix))
    create(index(:inbox_scans, [:expires_at, :id], prefix: @prefix))
    create_entries()
    create_actors()

    alter table(:read_receipts, prefix: @prefix) do
      modify(:completed_at, :timestamptz, null: true)
      add(:scan_id, :uuid)
      add(:after_message_id, :bigint)
    end

    create(
      constraint(:read_receipts, :read_receipts_progress_check,
        prefix: @prefix,
        check: """
        (completed_at IS NOT NULL AND scan_id IS NULL AND after_message_id IS NULL)
        OR (completed_at IS NULL AND scan_id IS NOT NULL AND after_message_id IS NOT NULL
          AND after_message_id > 0 AND affected_count > 0)
        """
      )
    )
  end

  defp create_entries do
    create table(:inbox_scan_entries, prefix: @prefix, primary_key: false) do
      add(
        :scan_id,
        references(:inbox_scans,
          type: :uuid,
          prefix: @prefix,
          with: [recipient_id: :recipient_id],
          on_delete: :restrict
        ),
        primary_key: true
      )

      add(
        :message_id,
        references(:messages,
          type: :bigint,
          prefix: @prefix,
          with: [recipient_id: :recipient_id],
          on_delete: :restrict
        ),
        primary_key: true
      )

      add(:recipient_id, :bigint, null: false)
      add(:activity_at, :timestamptz)
      add(:member_id, :bigint, null: false)
      add(:notice_id, :bigint, null: false)
      add(:boundary, :bigint)
      add(:actor_count, :bigint, null: false, default: 0)
      add(:full_coverage, :boolean, null: false, default: false)
      add(:eligible, :boolean, null: false, default: false)
      add(:unread, :boolean, null: false)
      timestamps()
    end

    execute("""
    ALTER TABLE messaging.inbox_scan_entries
      ADD CONSTRAINT inbox_scan_entries_anchor_fkey
      FOREIGN KEY (member_id, message_id, notice_id, recipient_id)
      REFERENCES messaging.message_members (id, message_id, notice_id, recipient_id)
      ON DELETE RESTRICT
    """)

    create(
      constraint(:inbox_scan_entries, :inbox_scan_entries_boundary_check,
        prefix: @prefix,
        check: """
        (boundary IS NULL OR boundary > 0) AND actor_count >= 0
        AND eligible = (activity_at IS NOT NULL)
        AND (eligible OR (boundary IS NULL AND actor_count = 0 AND NOT unread))
        """
      )
    )

    create(
      index(:inbox_scan_entries, [:scan_id, "activity_at DESC", "message_id DESC"],
        prefix: @prefix,
        where: "eligible",
        name: :inbox_scan_entries_order_index
      )
    )

    create(index(:inbox_scan_entries, [:message_id, :recipient_id], prefix: @prefix))
    create(index(:inbox_scan_entries, [:member_id], prefix: @prefix))
  end

  defp create_actors do
    create table(:inbox_scan_actors, prefix: @prefix, primary_key: false) do
      add(
        :scan_id,
        references(:inbox_scan_entries,
          type: :uuid,
          column: :scan_id,
          prefix: @prefix,
          with: [message_id: :message_id],
          on_delete: :restrict
        ),
        primary_key: true
      )

      add(:message_id, :bigint, primary_key: true)
      add(:actor_id, :bigint, primary_key: true)
      add(:activity_at, :timestamptz, null: false)
      add(:unread, :boolean, null: false)
      timestamps()
    end

    create(index(:inbox_scan_actors, [:actor_id], prefix: @prefix))
  end

  def down do
    execute(
      "LOCK TABLE messaging.inbox_scan_actors, messaging.inbox_scan_entries, messaging.inbox_scans, messaging.inbox_revisions, messaging.read_receipts IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.inbox_scans) OR EXISTS (SELECT 1 FROM messaging.inbox_revisions)
        OR EXISTS (SELECT 1 FROM messaging.read_receipts WHERE completed_at IS NULL) THEN
        RAISE EXCEPTION 'inbox scan storage is not empty';
      END IF;
    END
    $$
    """)

    drop(constraint(:read_receipts, :read_receipts_progress_check, prefix: @prefix))

    alter table(:read_receipts, prefix: @prefix) do
      remove(:after_message_id)
      remove(:scan_id)
      modify(:completed_at, :timestamptz, null: false)
    end

    for table <- [:inbox_scan_actors, :inbox_scan_entries, :inbox_scans, :inbox_revisions] do
      drop(table(table, prefix: @prefix))
    end

    drop(
      index(:message_members, [:recipient_id, :id],
        prefix: @prefix,
        name: :message_members_scan_index
      )
    )

    drop(
      index(:message_members, [:id, :message_id, :notice_id, :recipient_id],
        prefix: @prefix,
        name: :message_members_scan_anchor_index
      )
    )

    drop(
      index(:messages, [:id, :recipient_id], prefix: @prefix, name: :messages_scan_owner_index)
    )
  end
end
