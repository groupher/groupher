defmodule GroupherServer.Repo.Migrations.CreateObserverApiRequests do
  use Ecto.Migration

  def change do
    create table(:api_requests, prefix: "observer", primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:request_id, :string, null: false)
      add(:environment, :string)
      add(:occurred_at, :timestamptz, null: false)
      add(:duration_ms, :integer, null: false)
      add(:status, :integer, null: false)
    end

    create(
      constraint(:api_requests, :api_requests_environment_required,
        prefix: "observer",
        check: "environment IS NOT NULL AND environment <> ''",
        validate: false
      )
    )

    create(unique_index(:api_requests, [:request_id], prefix: "observer"))
    create(index(:api_requests, [:occurred_at, :id], prefix: "observer"))
    create(index(:credential_access_events, [:mode, :inserted_at, :id], prefix: "observer"))
  end
end
