defmodule GroupherServer.Repo.Migrations.AddCredentialListIndexes do
  use Ecto.Migration

  def change do
    create(index(:credentials, [:type, :inserted_at, :id], prefix: "account"))
    create(index(:credentials, [:user_id, :inserted_at, :id], prefix: "account"))
    create(index(:credentials, [:issuer_id, :inserted_at, :id], prefix: "account"))
  end
end
