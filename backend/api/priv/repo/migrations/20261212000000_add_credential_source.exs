defmodule GroupherServer.Repo.Migrations.AddCredentialSource do
  use Ecto.Migration

  def up do
    alter table(:credentials, prefix: "account") do
      add(:source, :string, null: false, default: "manual")
      add(:authorization_id, :uuid)
      add(:client_id, :string)
      modify(:secret_prefix, :string, null: true)
      modify(:secret_digest, :binary, null: true)
    end

    # Existing MCP secrets cannot establish the original consent channel.
    execute(
      "UPDATE account.credentials SET revoked_at = now() WHERE type = 'mcp' AND revoked_at IS NULL"
    )

    create(unique_index(:credentials, [:authorization_id], prefix: "account"))

    create(
      constraint(:credentials, :credential_source_shape,
        prefix: "account",
        check: """
        (source = 'manual' AND secret_prefix IS NOT NULL AND secret_digest IS NOT NULL
          AND authorization_id IS NULL AND client_id IS NULL)
        OR (source = 'oauth' AND type = 'mcp' AND secret_prefix IS NULL AND secret_digest IS NULL
          AND authorization_id IS NOT NULL AND client_id IS NOT NULL AND client_id <> '')
        """
      )
    )
  end

  def down do
    raise "Forward only: OAuth credentials have no manual secret"
  end
end
