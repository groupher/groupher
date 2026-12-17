defmodule GroupherServer.Repo.Migrations.AddFindingDispositions do
  use Ecto.Migration

  def change do
    alter table(:findings, prefix: "observer") do
      add(:status, :string, null: false, default: "open")
      add(:status_version, :integer, null: false, default: 0)
      add(:disposition_at, :timestamptz)
      add(:disposition_release, :string, size: 100)
      add(:recurrence_at, :timestamptz)
      add(:recurrence_release, :string, size: 100)
      add(:recurrence_from, :timestamptz)
      add(:recurrence_until, :timestamptz)
      add(:recurrence_ingested_before, :timestamptz)
    end

    create(
      constraint(:findings, :findings_valid_disposition,
        prefix: "observer",
        check: """
        status in ('open', 'resolved', 'ignored') and status_version >= 0
        and ((disposition_at is null) = (disposition_release is null))
        and ((recurrence_at is null) = (recurrence_release is null))
        and ((recurrence_from is null) = (recurrence_release is null))
        and ((recurrence_until is null) = (recurrence_release is null))
        and ((recurrence_ingested_before is null) = (recurrence_release is null))
        """
      )
    )

    create table(:finding_dispositions, primary_key: false, prefix: "observer") do
      add(
        :finding_id,
        references(:findings,
          column: :finding_id,
          type: :uuid,
          prefix: "observer",
          on_delete: :delete_all
        ),
        primary_key: true,
        null: false
      )

      add(:status_version, :integer, primary_key: true, null: false)
      add(:status, :string, null: false)
      add(:actor_id, :bigint, null: false)
      add(:release, :string, size: 100, null: false)
      add(:occurred_at, :timestamptz, null: false)
    end
  end
end
