defmodule GroupherServer.Repo.Migrations.AddInteractionHistoryRetentionFloor do
  use Ecto.Migration

  def change do
    alter table(:analysis_interaction_progress, prefix: "cms") do
      add(:retained_from, :timestamptz)
    end

    create(index(:analysis_interaction_checkpoints, [:cutoff_at, :id], prefix: "cms"))

    create(
      index(:analysis_interaction_actions, [:occurred_at, :event_id],
        prefix: "cms",
        name: :analysis_interaction_actions_retention_index
      )
    )
  end
end
