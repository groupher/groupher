defmodule GroupherServer.Repo.Migrations.CreateEventHubWork do
  use Ecto.Migration

  def change do
    alter table(:event_hub_events, prefix: "public") do
      add(:expected_routes, :map, null: false)
      add(:handoff, :map)
    end

    create(
      constraint(:event_hub_events, :event_hub_events_handoff_check,
        prefix: "public",
        check: """
        jsonb_typeof(expected_routes) = 'object' AND expected_routes <> '{}'::jsonb AND
        (dispatch_status = 'dispatched') = (handoff IS NOT NULL) AND
        (handoff IS NULL OR (jsonb_typeof(handoff) = 'object' AND handoff <> '{}'::jsonb))
        """
      )
    )

    create table(:event_hub_work_items, prefix: "public", primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:event_id, references(:event_hub_events, prefix: "public", type: :uuid), null: false)
      add(:listener_key, :text, null: false)
      add(:item_key, :text, null: false)
      add(:partition, :integer, null: false, default: 0)
      add(:completed_at, :timestamptz)
      add_execution_fields()
    end

    create(
      unique_index(:event_hub_work_items, [:listener_key, :event_id, :item_key], prefix: "public")
    )

    create(index(:event_hub_work_items, [:event_id], prefix: "public"))

    create(
      index(:event_hub_work_items, [:listener_key, :partition, :available_at, :id],
        prefix: "public",
        name: :event_hub_work_items_due_index,
        where: "status = 'pending'"
      )
    )

    create(
      constraint(:event_hub_work_items, :event_hub_work_items_identity_check,
        prefix: "public",
        check: """
        octet_length(item_key) BETWEEN 1 AND 1536 AND partition >= 0 AND
        status IN ('pending', 'claimed', 'failed', 'completed') AND
        (status = 'completed') = (completed_at IS NOT NULL)
        """
      )
    )

    create table(:event_hub_progress, prefix: "public", primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:listener_key, :text, null: false)
      add(:target_key, :text, null: false)
      add(:requested, :bigint, null: false)
      add(:applied, :bigint, null: false, default: 0)
      add(:captured_requested, :bigint)
      add(:oldest_pending_at, :timestamptz)
      add(:last_applied_at, :timestamptz)
      add_execution_fields()
    end

    create(unique_index(:event_hub_progress, [:listener_key, :target_key], prefix: "public"))

    create(
      index(:event_hub_progress, [:listener_key, :oldest_pending_at, :id],
        prefix: "public",
        where: "status = 'pending' AND requested > applied"
      )
    )

    create(
      constraint(:event_hub_progress, :event_hub_progress_coverage_check,
        prefix: "public",
        check: """
        octet_length(target_key) BETWEEN 1 AND 1536 AND
        status IN ('pending', 'claimed', 'failed') AND
        requested >= 1 AND applied BETWEEN 0 AND requested AND
        (requested > applied) = (oldest_pending_at IS NOT NULL) AND
        (requested > applied OR status = 'pending') AND
        (status = 'claimed') = (captured_requested IS NOT NULL) AND
        (captured_requested IS NULL OR (applied < captured_requested AND captured_requested <= requested))
        """
      )
    )

    execution_constraints(:event_hub_work_items, :event_hub_work_items_execution_check)
    execution_constraints(:event_hub_progress, :event_hub_progress_execution_check)
  end

  defp add_execution_fields do
    add(:status, :text, null: false, default: "pending")
    add(:available_at, :timestamptz, null: false)
    add(:lease_until, :timestamptz)
    add(:claim_generation, :bigint, null: false, default: 0)
    add(:attempts, :integer, null: false, default: 0)
    add(:failure_generation, :bigint, null: false, default: 0)
    add(:last_error_code, :text)
    timestamps()
  end

  defp execution_constraints(table, name) do
    create(index(table, [:lease_until, :id], prefix: "public", where: "status = 'claimed'"))

    create(
      constraint(table, name,
        prefix: "public",
        check: """
        octet_length(listener_key) BETWEEN 1 AND 128 AND
        claim_generation >= 0 AND attempts >= 0 AND failure_generation >= 0 AND
        (status = 'claimed') = (lease_until IS NOT NULL) AND
        (status <> 'claimed' OR claim_generation > 0) AND
        (last_error_code IS NULL OR octet_length(last_error_code) BETWEEN 1 AND 128) AND
        (status <> 'failed' OR (last_error_code IS NOT NULL AND failure_generation > 0))
        """
      )
    )
  end
end
