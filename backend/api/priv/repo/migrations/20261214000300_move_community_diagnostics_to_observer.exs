defmodule GroupherServer.Repo.Migrations.MoveCommunityDiagnosticsToObserver do
  use Ecto.Migration

  @tables [
    logger_events: :diagnostic_events,
    logger_inputs: :ticket_projection_inputs,
    logger_read_audits: :diagnostic_read_audits
  ]

  def up do
    execute("CREATE SCHEMA observer")

    for {old_name, new_name} <- @tables do
      execute("ALTER TABLE cms.#{old_name} SET SCHEMA observer")
      rename(table(old_name, prefix: "observer"), to: table(new_name, prefix: "observer"))
    end

    alter table(:diagnostic_events, prefix: "observer") do
      add(:initiator_type, :string)
    end
  end

  def down do
    alter table(:diagnostic_events, prefix: "observer") do
      remove(:initiator_type)
    end

    for {old_name, new_name} <- Enum.reverse(@tables) do
      rename(table(new_name, prefix: "observer"), to: table(old_name, prefix: "observer"))
      execute("ALTER TABLE observer.#{old_name} SET SCHEMA cms")
    end

    execute("DROP SCHEMA observer")
  end
end
