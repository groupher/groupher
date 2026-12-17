defmodule GroupherServer.Repo.Migrations.CreateCommunityWidgets do
  use Ecto.Migration

  def change do
    create table(:community_widgets, prefix: "cms") do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:public_id, :string, size: 24, null: false)
      add(:enabled, :boolean, null: false)
      add(:allowed_origins, {:array, :text}, null: false)
      add(:created_by_id, references(:users, prefix: "account", on_delete: :nilify_all))
      add(:updated_by_id, references(:users, prefix: "account", on_delete: :nilify_all))
      timestamps()
    end

    create(unique_index(:community_widgets, [:community_id], prefix: "cms"))
    create(unique_index(:community_widgets, [:public_id], prefix: "cms"))

    create table(:community_widget_events, prefix: "cms") do
      add(:widget_id, references(:community_widgets, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:actor_id, references(:users, prefix: "account", on_delete: :nilify_all))
      add(:changes, :map, null: false)
      timestamps(updated_at: false)
    end

    create(index(:community_widget_events, [:widget_id, :id], prefix: "cms"))
  end
end
