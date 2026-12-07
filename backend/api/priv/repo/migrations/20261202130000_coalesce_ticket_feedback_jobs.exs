defmodule GroupherServer.Repo.Migrations.CoalesceTicketFeedbackJobs do
  use Ecto.Migration

  def change do
    create table(:ticket_feedback_wakeups, primary_key: false, prefix: "cms") do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:post_id, :uuid, primary_key: true)
      add(:change_id, :bigint, null: false)
    end
  end
end
