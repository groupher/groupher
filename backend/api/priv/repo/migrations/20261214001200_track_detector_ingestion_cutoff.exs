defmodule GroupherServer.Repo.Migrations.TrackDetectorIngestionCutoff do
  use Ecto.Migration

  def change do
    alter table(:detector_states, prefix: "observer") do
      add(:completed_ingested_before, :timestamptz)
    end
  end
end
