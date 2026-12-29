defmodule GroupherServer.Repo.Migrations.CreateEventHubEvents do
  use Ecto.Migration

  def change do
    create table(:event_hub_events, prefix: "public", primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:type, :text, null: false)
      add(:business_key, :text, null: false)
      add(:payload_version, :integer, null: false)
      add(:payload, :map, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:suboperation_ref, :text)
      add(:causation_id, :uuid)
      add(:occurred_at, :timestamptz, null: false)
      add(:dispatch_status, :text, null: false, default: "pending")
      add(:available_at, :timestamptz, null: false)
      add(:attempts, :integer, null: false, default: 0)
      add(:failure_generation, :bigint, null: false, default: 0)
      add(:last_error_code, :text)
      add(:dispatched_at, :timestamptz)
      timestamps()
    end

    create(unique_index(:event_hub_events, [:type, :business_key], prefix: "public"))

    create(
      index(:event_hub_events, [:available_at, :id],
        prefix: "public",
        where: "dispatch_status = 'pending'"
      )
    )

    create(
      constraint(:event_hub_events, :event_hub_events_identity_check,
        prefix: "public",
        check: """
        octet_length(type) BETWEEN 1 AND 128 AND
        octet_length(business_key) BETWEEN 1 AND 1024 AND
        (suboperation_ref IS NULL OR octet_length(suboperation_ref) BETWEEN 1 AND 512) AND
        payload_version > 0 AND jsonb_typeof(payload) = 'object'
        """
      )
    )

    create(
      constraint(:event_hub_events, :event_hub_events_dispatch_check,
        prefix: "public",
        check: """
        dispatch_status IN ('pending', 'failed', 'dispatched') AND
        attempts >= 0 AND failure_generation >= 0 AND
        (dispatch_status = 'dispatched') = (dispatched_at IS NOT NULL) AND
        (last_error_code IS NULL OR octet_length(last_error_code) BETWEEN 1 AND 128) AND
        (dispatch_status <> 'failed' OR (last_error_code IS NOT NULL AND failure_generation > 0))
        """
      )
    )
  end
end
