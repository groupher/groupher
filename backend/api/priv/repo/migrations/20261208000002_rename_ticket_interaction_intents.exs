defmodule GroupherServer.Repo.Migrations.RenameTicketInteractionIntents do
  use Ecto.Migration

  def change do
    rename(table(:ticket_feedback_changes, prefix: "cms"),
      to: table(:ticket_interaction_intents, prefix: "cms")
    )
  end
end
