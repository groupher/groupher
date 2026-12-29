defmodule GroupherServer.Repo.Migrations.SwitchCredentialFieldsAndAudits do
  use Ecto.Migration

  @accounts "accounts"
  @observer "observer"

  def up do
    rename(table(:credentials, prefix: @accounts), :type, to: :mode)
    rename(table(:credentials, prefix: @accounts), :source, to: :type)

    execute(
      "ALTER TABLE accounts.credentials RENAME CONSTRAINT credentials_type_check TO credentials_mode_check"
    )

    execute(
      "ALTER TABLE accounts.credentials RENAME CONSTRAINT credential_source_shape TO credential_type_shape"
    )

    rename(
      index(:credentials, [:mode, :expires_at],
        prefix: @accounts,
        name: :credentials_type_expires_at_index
      ),
      to: :credentials_mode_expires_at_index
    )

    rename(
      index(:credentials, [:mode, :inserted_at, :id],
        prefix: @accounts,
        name: :credentials_type_inserted_at_id_index
      ),
      to: :credentials_mode_inserted_at_id_index
    )

    # Historical audit records lack the trusted channel and source fields.
    rename(table(:credential_audit_events, prefix: @accounts),
      to: table(:credential_audit_events_history, prefix: @accounts)
    )

    rename(table(:credential_request_events, prefix: @accounts),
      to: table(:credential_request_events_history, prefix: @accounts)
    )

    create_management_audits()
    create_access_events()
  end

  def down do
    raise "Restore the pre-cutover database backup to preserve credential audit history"
  end

  defp create_management_audits do
    create table(:credential_management_audits, prefix: @accounts) do
      add(:credential_id, :bigint)
      add(:grant_id, :bigint)
      add(:actor_id, :bigint)
      add(:community_id, :bigint)
      add(:mode, :string)
      add(:type, :string, null: false)
      add(:event_type, :string, null: false)
      add(:permissions_before, :map)
      add(:permissions_after, :map)
      add(:result, :string, null: false)
      add(:request_id, :string, null: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(
      constraint(:credential_management_audits, :credential_management_mode_type_check,
        prefix: @accounts,
        check: """
        ((mode IS NOT NULL AND mode IN ('api', 'mcp')) OR (mode IS NULL AND result = 'error'))
        AND (type = 'manual' OR (type = 'oauth' AND mode IS NOT DISTINCT FROM 'mcp'))
        """
      )
    )

    create(
      constraint(:credential_management_audits, :credential_management_permissions_check,
        prefix: @accounts,
        check: """
        (permissions_before IS NULL OR jsonb_typeof(permissions_before) = 'object')
        AND (permissions_after IS NULL OR jsonb_typeof(permissions_after) = 'object')
        """
      )
    )

    create(
      index(:credential_management_audits, [:credential_id, :inserted_at], prefix: @accounts)
    )

    create(index(:credential_management_audits, [:grant_id, :inserted_at], prefix: @accounts))
    create(index(:credential_management_audits, [:actor_id, :inserted_at], prefix: @accounts))
    create(index(:credential_management_audits, [:request_id], prefix: @accounts))
  end

  defp create_access_events do
    create table(:credential_access_events, prefix: @observer) do
      add(:credential_id, :bigint)
      add(:grant_id, :bigint)
      add(:community_id, :bigint)
      add(:mode, :string, null: false)
      add(:type, :string)
      add(:transport, :string)
      add(:client, :string, size: 80)
      add(:client_version, :string, size: 40)
      add(:action, :string)
      add(:result, :string, null: false)
      add(:reason, :string)
      add(:request_id, :string, null: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(
      constraint(:credential_access_events, :credential_access_mode_type_check,
        prefix: @observer,
        check: """
        mode IN ('api', 'mcp')
        AND ((credential_id IS NULL AND type IS NULL AND result = 'deny')
          OR (credential_id IS NOT NULL AND type IS NOT NULL
            AND (type = 'manual' OR (type = 'oauth' AND mode = 'mcp'))))
        """
      )
    )

    create(
      constraint(:credential_access_events, :credential_access_transport_check,
        prefix: @observer,
        check: "transport IN ('http', 'stdio')"
      )
    )

    create(index(:credential_access_events, [:credential_id, :inserted_at], prefix: @observer))
    create(index(:credential_access_events, [:request_id], prefix: @observer))
    create(index(:credential_access_events, [:community_id, :inserted_at], prefix: @observer))
    create(index(:credential_access_events, [:mode, :inserted_at], prefix: @observer))
  end
end
