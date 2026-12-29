defmodule GroupherServer.Repo.Migrations.CreateEventHubRetirements do
  use Ecto.Migration

  def change do
    create table(:event_hub_retirements, prefix: "public", primary_key: false) do
      add(:event_id, :uuid, primary_key: true)
      add(:event_type, :text, null: false)
      add(:key_digest, :binary, null: false)
      timestamps(updated_at: false)
    end

    create(unique_index(:event_hub_retirements, [:event_type, :key_digest], prefix: "public"))

    create(
      constraint(:event_hub_retirements, :event_hub_retirements_identity_check,
        prefix: "public",
        check: "octet_length(event_type) BETWEEN 1 AND 128 AND octet_length(key_digest) = 32"
      )
    )
  end
end
