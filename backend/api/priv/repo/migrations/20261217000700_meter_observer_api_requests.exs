defmodule GroupherServer.Repo.Migrations.MeterObserverApiRequests do
  use Ecto.Migration

  def change do
    alter table(:api_requests, prefix: "observer") do
      add(:credential_id, :bigint)
      add(:community_ids, {:array, :bigint})
      modify(:status, :integer, null: true, from: {:integer, null: false})
      modify(:duration_ms, :integer, null: true, from: {:integer, null: false})
    end

    create(index(:api_requests, [:credential_id, :occurred_at], prefix: "observer"))
    create(index(:api_requests, [:community_ids], prefix: "observer", using: :gin))
  end
end
