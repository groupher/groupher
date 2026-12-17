defmodule GroupherServer.Repo.Migrations.CreateCredentials do
  use Ecto.Migration

  def up do
    create table(:credentials, prefix: "account") do
      add(:user_id, references(:users, prefix: "account", on_delete: :restrict), null: false)
      add(:issuer_id, references(:users, prefix: "account", on_delete: :restrict), null: false)
      add(:type, :string, null: false)
      add(:name, :string, null: false)
      add(:secret_prefix, :string, null: false)
      add(:secret_digest, :binary, null: false)
      add(:expires_at, :timestamptz, null: false)
      add(:revoked_at, :timestamptz)
      add(:last_used_at, :timestamptz)
      timestamps()
    end

    execute(
      "ALTER TABLE account.credentials ADD CONSTRAINT credentials_type_check CHECK (type IN ('api', 'mcp'))"
    )

    create(unique_index(:credentials, [:secret_digest], prefix: "account"))
    create(index(:credentials, [:type, :expires_at], prefix: "account"))

    create table(:credential_grants, prefix: "account") do
      add(:credential_id, references(:credentials, prefix: "account", on_delete: :delete_all),
        null: false
      )

      add(:community_id, references(:communities, prefix: "cms", on_delete: :restrict),
        null: false
      )

      add(:permissions, :map, null: false)
      timestamps()
    end

    execute(
      "ALTER TABLE account.credential_grants ADD CONSTRAINT credential_grants_permissions_object_check CHECK (jsonb_typeof(permissions) = 'object')"
    )

    create(unique_index(:credential_grants, [:credential_id, :community_id], prefix: "account"))
    create(index(:credential_grants, [:community_id, :credential_id], prefix: "account"))

    create table(:credential_audit_events, prefix: "account") do
      add(:credential_id, :bigint)
      add(:grant_id, :bigint)
      add(:actor_id, :bigint)
      add(:community_id, :bigint)
      add(:event_type, :string, null: false)
      add(:permissions_before, :map)
      add(:permissions_after, :map)
      add(:result, :string, null: false)
      add(:request_id, :string, null: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    execute(
      "ALTER TABLE account.credential_audit_events ADD CONSTRAINT credential_audit_permissions_before_check CHECK (permissions_before IS NULL OR jsonb_typeof(permissions_before) = 'object')"
    )

    execute(
      "ALTER TABLE account.credential_audit_events ADD CONSTRAINT credential_audit_permissions_after_check CHECK (permissions_after IS NULL OR jsonb_typeof(permissions_after) = 'object')"
    )

    create(index(:credential_audit_events, [:credential_id, :inserted_at], prefix: "account"))
    create(index(:credential_audit_events, [:grant_id, :inserted_at], prefix: "account"))
    create(index(:credential_audit_events, [:actor_id, :inserted_at], prefix: "account"))
    create(index(:credential_audit_events, [:request_id], prefix: "account"))

    create table(:credential_request_events, prefix: "account") do
      add(:credential_id, :bigint)
      add(:grant_id, :bigint)
      add(:community_id, :bigint)
      add(:action, :string)
      add(:result, :string, null: false)
      add(:reason, :string)
      add(:request_id, :string, null: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(index(:credential_request_events, [:credential_id, :inserted_at], prefix: "account"))
    create(index(:credential_request_events, [:request_id], prefix: "account"))
    create(index(:credential_request_events, [:community_id, :inserted_at], prefix: "account"))

    execute("DROP TABLE IF EXISTS cms.api_tokens")
    execute("DROP TABLE IF EXISTS account.mcp_authorizations")
    execute("DROP TABLE IF EXISTS account.api_tokens")
  end

  def down do
    raise "Credential/Grant migration is forward-only; restore the database from backup"
  end
end
