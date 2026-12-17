defmodule GroupherServer.Repo.Migrations.CreateCommunityApiRequests do
  use Ecto.Migration

  def change do
    create table(:community_api_requests, prefix: "observer") do
      add(:credential_id, :bigint, null: false)
      add(:community_ids, {:array, :bigint}, null: false)
      add(:request_id, :string, null: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(index(:community_api_requests, [:credential_id, :inserted_at], prefix: "observer"))
    create(unique_index(:community_api_requests, [:request_id], prefix: "observer"))
    create(index(:community_api_requests, [:community_ids], prefix: "observer", using: :gin))
  end
end
