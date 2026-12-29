defmodule GroupherServer.Repo.Migrations.CreateEventHubRecoveries do
  use Ecto.Migration

  def change do
    create table(:event_hub_recoveries, prefix: "public", primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:operation_ref, :uuid, null: false)
      add(:work_type, :text, null: false)
      add(:work_id, :uuid, null: false)
      add(:failure_generation, :bigint, null: false)
      add(:listener_key, :text)
      add(:actor_type, :text, null: false)
      add(:actor_ref, :text, null: false)
      add(:reason_code, :text, null: false)
      add(:previous_error_code, :text, null: false)
      add(:previous_attempts, :integer, null: false)
      add(:previous_claim_generation, :bigint)
      timestamps(updated_at: false)
    end

    create(unique_index(:event_hub_recoveries, [:operation_ref], prefix: "public"))

    create(
      unique_index(:event_hub_recoveries, [:work_type, :work_id, :failure_generation],
        prefix: "public",
        name: :event_hub_recoveries_failure_index
      )
    )

    create(
      constraint(:event_hub_recoveries, :event_hub_recoveries_identity_check,
        prefix: "public",
        check: """
        work_type IN ('event', 'work_item', 'progress') AND
        failure_generation > 0 AND previous_attempts >= 0 AND
        ((work_type = 'event' AND listener_key IS NULL AND previous_claim_generation IS NULL)
          OR (work_type IN ('work_item', 'progress') AND listener_key IS NOT NULL AND
              octet_length(listener_key) BETWEEN 1 AND 128 AND previous_claim_generation IS NOT NULL
              AND previous_claim_generation > 0))
        """
      )
    )

    create(
      constraint(:event_hub_recoveries, :event_hub_recoveries_audit_check,
        prefix: "public",
        check: """
        actor_type IN ('platform', 'owner') AND
        octet_length(actor_ref) BETWEEN 1 AND 128 AND btrim(actor_ref) <> '' AND
        octet_length(reason_code) BETWEEN 1 AND 128 AND reason_code ~ '^[a-z][a-z0-9_]*$' AND
        octet_length(previous_error_code) BETWEEN 1 AND 128 AND
        previous_error_code ~ '^[a-z][a-z0-9_]*$'
        """
      )
    )
  end
end
