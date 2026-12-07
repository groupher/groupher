defmodule GroupherServer.Repo.Migrations.SnapshotTicketFeedbackInitiator do
  use Ecto.Migration

  def change do
    alter table(:ticket_feedback_changes, prefix: "cms") do
      add(:initiator_key, :string)
    end
  end
end
