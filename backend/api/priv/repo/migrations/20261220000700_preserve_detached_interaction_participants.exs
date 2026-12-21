defmodule GroupherServer.Repo.Migrations.PreserveDetachedInteractionParticipants do
  use Ecto.Migration

  def change do
    alter table(:interaction_events, prefix: "cms") do
      add(:participant_ref, :uuid)
    end
  end
end
