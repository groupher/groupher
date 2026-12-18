defmodule GroupherServer.Repo.Migrations.MonitorDetectorAttempts do
  use Ecto.Migration

  def change do
    alter table(:detector_states, prefix: "monitor") do
      add(:attempt_id, :uuid)
      add(:attempt_sequence, :bigint, null: false, default: 0)
      add(:attempt_status, :string)
      add(:attempt_version, :integer)
      add(:attempt_from, :timestamptz)
      add(:attempt_until, :timestamptz)
      add(:attempt_ingested_before, :timestamptz)
      add(:attempt_started_at, :timestamptz)
      add(:attempt_deadline, :timestamptz)
      add(:attempt_finished_at, :timestamptz)
      add(:attempt_reason, :string)
      add(:group_state, :map, null: false, default: %{})
      add(:group_baseline, :map, null: false, default: %{})
      add(:baseline_until, :timestamptz)
      add(:baseline_version, :integer)
    end

    alter table(:findings, prefix: "monitor") do
      add(:evaluation_status, :string)
      add(:sample_count, :integer)
      add(:last_confirmed_at, :timestamptz)
    end
  end
end
