defmodule GroupherServer.Repo.Migrations.PreserveMcpFindingEvidence do
  use Ecto.Migration

  def change do
    alter table(:findings, prefix: "observer") do
      add(:recurrence_snapshot, :map)
      add(:history_until, :timestamptz)
      add(:history_ingested_before, :timestamptz)
    end

    alter table(:finding_dispositions, prefix: "observer") do
      add(:evidence_snapshot, :map)
    end
  end
end
