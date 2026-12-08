defmodule GroupherServer.Repo.Migrations.LinkTicketFeedbackOperation do
  use Ecto.Migration

  def change do
    alter table(:ticket_feedback_changes, prefix: "cms") do
      add(:operation_ref, :uuid)
    end
  end
end
