defmodule GroupherServer.Repo.Migrations.CreateObserverFindings do
  use Ecto.Migration

  def change do
    create table(:detector_states, prefix: "observer") do
      add(:environment, :string, null: false)
      add(:scope_key, :string, null: false)
      add(:detector, :string, null: false)
      add(:detector_version, :integer, null: false)
      add(:completed_until, :timestamptz)
      add(:succeeded_at, :timestamptz)

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all))
    end

    create(
      unique_index(:detector_states, [:environment, :scope_key, :detector], prefix: "observer")
    )

    create table(:findings, primary_key: false, prefix: "observer") do
      add(:finding_id, :uuid, primary_key: true)
      add(:environment, :string, null: false)
      add(:scope_key, :string, null: false)
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all))
      add(:source, :string, null: false)
      add(:component, :string, null: false)
      add(:detector, :string, null: false)
      add(:detector_version, :integer, null: false)
      add(:reason, :string, null: false)
      add(:title, :string, null: false)
      add(:active, :boolean, null: false, default: true)
      add(:occurrences, :integer, null: false)
      add(:ratio_ppm, :integer, null: false, default: 0)
      add(:metrics, :map, null: false)
      add(:evidence_refs, {:array, :uuid}, null: false)
      add(:evidence_metadata, :map, null: false, default: %{})
      add(:first_seen_at, :timestamptz, null: false)
      add(:last_seen_at, :timestamptz, null: false)
      add(:computed_at, :timestamptz, null: false)
      add(:window_from, :timestamptz, null: false)
      add(:window_until, :timestamptz, null: false)
      add(:ingested_before, :timestamptz, null: false)
    end

    create(
      unique_index(
        :findings,
        [:environment, :scope_key, :detector, :source, :component, :reason],
        prefix: "observer",
        name: :findings_group_index
      )
    )

    create(
      index(:findings, [:environment, :scope_key, :active, :last_seen_at, :finding_id],
        prefix: "observer",
        name: :findings_scope_recent_index
      )
    )

    create(index(:detector_states, [:community_id], prefix: "observer"))
    create(index(:findings, [:community_id], prefix: "observer"))
  end
end
