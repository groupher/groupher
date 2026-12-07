defmodule GroupherServer.Repo.Migrations.CreateCommunityApiTokens do
  use Ecto.Migration

  def change do
    create table(:api_tokens, prefix: "cms") do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:user_id, references(:users, prefix: "account", on_delete: :delete_all), null: false)
      add(:name, :string, null: false)
      add(:prefix, :string, null: false)
      add(:token_digest, :binary, null: false)
      add(:permissions, :map, null: false)
      add(:expires_at, :timestamptz, null: false)
      add(:revoked_at, :timestamptz)
      add(:request_window, :bigint)
      add(:request_count, :integer, default: 0, null: false)
      timestamps()
    end

    create(unique_index(:api_tokens, [:token_digest], prefix: "cms"))
    create(index(:api_tokens, [:community_id, :id], prefix: "cms"))
  end
end
