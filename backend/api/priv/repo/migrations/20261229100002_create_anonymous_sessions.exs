defmodule GroupherServer.Repo.Migrations.CreateAnonymousSessions do
  use Ecto.Migration

  def change do
    create table(:anonymous_sessions, primary_key: false, prefix: "accounts") do
      add(:id, :uuid, primary_key: true)
      add(:user_id, references(:users, prefix: "accounts"), null: false)

      add(:widget_id, references(:community_widgets, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:partition_key, :uuid, null: false)
      add(:initial_digest, :binary, null: false)
      add(:refresh_digest, :binary, null: false)
      add(:generation, :integer, null: false, default: 0)
      add(:rotation_id, :uuid)
      add(:expires_at, :timestamptz, null: false)
      add(:revoked_at, :timestamptz)
      timestamps()
    end

    create(unique_index(:anonymous_sessions, [:widget_id, :initial_digest], prefix: "accounts"))
    create(unique_index(:anonymous_sessions, [:partition_key], prefix: "accounts"))
    create(unique_index(:anonymous_sessions, [:refresh_digest], prefix: "accounts"))
    create(index(:anonymous_sessions, [:expires_at], prefix: "accounts"))
    create(index(:anonymous_sessions, [:user_id], prefix: "accounts"))
  end
end
