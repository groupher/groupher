defmodule GroupherServer.Repo.Migrations.MonitorCompletedWindow do
  use Ecto.Migration

  def change do
    alter table(:detector_states, prefix: "monitor") do
      add(:completed_from, :timestamptz)
    end
  end
end
