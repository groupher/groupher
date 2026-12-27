defmodule GroupherServer.Repo.Migrations.CreateDirectPreferences do
  use Ecto.Migration

  def up do
    create table(:direct_preferences, prefix: "messaging", primary_key: false) do
      add(:recipient_id, :bigint, primary_key: true)
      add(:enabled, :boolean, null: false)
      add(:generation, :bigint, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:changed_at, :timestamptz, null: false)
    end

    create(
      constraint(:direct_preferences, :direct_preferences_positive,
        prefix: "messaging",
        check: "recipient_id > 0 AND generation > 0"
      )
    )

    create table(:direct_mention_proofs, prefix: "messaging", primary_key: false) do
      add(:instance_id, :uuid, primary_key: true)
      add(:scope_ref, :bigint, primary_key: true)
      add(:recipient_id, :bigint, null: false)
      add(:occurrence_ref, :uuid, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:generation, :bigint)
      add(:enabled, :boolean)
      add(:operation_ref, :uuid)
    end

    create(
      unique_index(:direct_mention_proofs, [:recipient_id, :occurrence_ref, :scope_ref],
        prefix: "messaging"
      )
    )

    create(
      constraint(:direct_mention_proofs, :direct_mention_proofs_identity,
        prefix: "messaging",
        check: """
        recipient_id > 0 AND scope_ref > 0 AND
        ((generation IS NULL AND operation_ref IS NULL AND enabled IS NULL)
          OR (generation IS NOT NULL AND generation > 0 AND operation_ref IS NOT NULL AND enabled IS NOT NULL))
        """
      )
    )
  end

  def down do
    execute(
      "LOCK TABLE messaging.direct_preferences, messaging.direct_mention_proofs IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.direct_preferences)
         OR EXISTS (SELECT 1 FROM messaging.direct_mention_proofs) THEN
        RAISE EXCEPTION 'direct mention evidence exists';
      END IF;
    END
    $$
    """)

    drop(table(:direct_mention_proofs, prefix: "messaging"))
    drop(table(:direct_preferences, prefix: "messaging"))
  end
end
