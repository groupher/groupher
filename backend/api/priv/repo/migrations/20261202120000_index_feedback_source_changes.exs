defmodule GroupherServer.Repo.Migrations.IndexFeedbackSourceChanges do
  use Ecto.Migration

  def change do
    create(index(:ticket_feedback_paths, [:post_id, :community_id, :ticket_id], prefix: "cms"))

    create(
      index(:ticket_feedback_changes, [:post_id, :community_id],
        prefix: "cms",
        where: "user_id IS NULL"
      )
    )
  end
end
