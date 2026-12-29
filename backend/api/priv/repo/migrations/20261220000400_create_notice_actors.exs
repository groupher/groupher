defmodule GroupherServer.Repo.Migrations.CreateNoticeActors do
  use Ecto.Migration

  def change do
    create table(:notice_actors, prefix: "messaging") do
      add(
        :notice_id,
        references(:notices, prefix: "messaging", type: :bigint, on_delete: :delete_all),
        null: false
      )

      add(:user_id, :bigint, null: false)
      timestamps()
    end

    create(unique_index(:notice_actors, [:notice_id, :user_id], prefix: "messaging"))
    create(index(:notice_actors, [:user_id], prefix: "messaging"))
  end
end
