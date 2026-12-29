defmodule GroupherServer.Repo.Migrations.EnforceObserverEnvironment do
  use Ecto.Migration

  @tables [
    :diagnostic_events,
    :mcp_calls,
    :credential_access_events,
    :diagnostic_read_audits
  ]

  def up do
    alter table(:diagnostic_read_audits, prefix: "observer") do
      add(:environment, :string)
    end

    for name <- @tables do
      execute("""
      ALTER TABLE observer.#{name}
        ALTER COLUMN environment DROP DEFAULT,
        ALTER COLUMN environment DROP NOT NULL,
        ADD CONSTRAINT #{name}_environment_required
          CHECK (environment IS NOT NULL AND environment <> '') NOT VALID
      """)
    end

    execute("""
    ALTER TABLE observer.mcp_feedback_quotas
      ADD COLUMN environment varchar(255) NOT NULL DEFAULT '',
      DROP CONSTRAINT mcp_feedback_quotas_pkey,
      ADD PRIMARY KEY (environment, subject)
    """)

    execute("""
    ALTER TABLE observer.mcp_feedback_quotas
      ALTER COLUMN environment DROP DEFAULT,
      ADD CONSTRAINT feedback_quota_environment_required CHECK (environment <> '') NOT VALID
    """)
  end

  def down do
    raise Ecto.MigrationError,
          "Observer V2 cannot be rolled back in place. Restore a verified pre-upgrade backup."
  end
end
