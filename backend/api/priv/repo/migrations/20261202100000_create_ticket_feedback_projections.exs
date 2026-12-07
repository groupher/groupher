defmodule GroupherServer.Repo.Migrations.CreateTicketFeedbackProjections do
  use Ecto.Migration

  def change do
    create table(:ticket_feedback_paths, prefix: "cms", primary_key: false) do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:post_id, :uuid, primary_key: true)
      add(:ticket_id, :uuid, primary_key: true)
    end

    create(index(:ticket_feedback_paths, [:community_id, :ticket_id], prefix: "cms"))

    create table(:ticket_feedback_members, prefix: "cms", primary_key: false) do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:scope, :text, primary_key: true)
      add(:user_id, :bigint, primary_key: true)
      add(:user_ref, :text, null: false, collation: "C")
      add(:reasons, {:array, :text}, null: false)
      add(:source_count, :integer, null: false)
    end

    create(
      unique_index(:ticket_feedback_members, [:community_id, :scope, :user_ref], prefix: "cms")
    )

    create(index(:ticket_feedback_members, [:user_id, :community_id, :scope], prefix: "cms"))

    create table(:ticket_feedback_summaries, prefix: "cms", primary_key: false) do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:scope, :text, primary_key: true)
      add(:participants_count, :integer, null: false, default: 0)
      add(:membership_revision, :bigint, null: false, default: 0)
      add(:relation_revision, :bigint, null: false, default: 0)
      add(:preview_users, {:array, :map}, null: false, default: [])
    end

    create table(:ticket_feedback_changes, prefix: "cms") do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:post_id, :uuid, null: false)
      add(:user_id, :bigint)
      add(:ticket_ids, {:array, :uuid}, null: false)
      add(:failed, :boolean, null: false, default: false)
      timestamps(updated_at: false)
    end

    create(index(:ticket_feedback_changes, [:community_id, :id], prefix: "cms"))
    create(index(:ticket_feedback_changes, [:community_id, :post_id], prefix: "cms"))
    create(index(:ticket_feedback_changes, [:ticket_ids], prefix: "cms", using: :gin))
  end
end
