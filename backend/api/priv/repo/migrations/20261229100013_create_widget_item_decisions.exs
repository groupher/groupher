defmodule GroupherServer.Repo.Migrations.CreateWidgetItemDecisions do
  use Ecto.Migration

  def change do
    create table(:widget_item_decisions, prefix: "cms") do
      add(:submission_id, references(:widget_submissions, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:item_type, :string, null: false)
      add(:item_key, :string, null: false)
      add(:removed, :boolean, null: false)
      add(:actor_id, references(:users, prefix: "accounts", on_delete: :nilify_all))
      add(:command_id, :uuid, null: false)
      timestamps(updated_at: false)
    end

    create(
      constraint(:widget_item_decisions, :widget_item_decisions_type,
        prefix: "cms",
        check: "item_type IN ('annotation', 'attachment')"
      )
    )

    create(unique_index(:widget_item_decisions, [:command_id], prefix: "cms"))

    create(
      index(:widget_item_decisions, [:submission_id, :item_type, :item_key, :id], prefix: "cms")
    )
  end
end
