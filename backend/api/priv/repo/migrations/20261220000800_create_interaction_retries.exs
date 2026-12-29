defmodule GroupherServer.Repo.Migrations.CreateInteractionRetries do
  use Ecto.Migration

  def change do
    create table(:interaction_retries, prefix: "cms") do
      add(:work_kind, :string, null: false)
      add(:work_id, :bigint, null: false)
      add(:generation, :bigint, null: false)
      add(:consumer, :string, null: false)
      add(:target_ref, :string, null: false)
      add(:event_ref, :uuid)
      add(:actor_ref, :bigint)
      add(:operation_ref, :uuid, null: false)
      add(:reason, :text, null: false)
      timestamps(updated_at: false)
    end

    create(unique_index(:interaction_retries, [:work_kind, :work_id, :generation], prefix: "cms"))
    create(index(:interaction_retries, [:actor_ref], prefix: "cms"))

    create(
      index(:interaction_events, [:inserted_at, :id], prefix: "cms", where: "NOT wakeup_pending")
    )
  end
end
