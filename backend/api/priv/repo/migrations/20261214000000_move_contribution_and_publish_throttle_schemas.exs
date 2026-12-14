defmodule GroupherServer.Repo.Migrations.MoveContributionAndPublishThrottleSchemas do
  use Ecto.Migration

  def up do
    execute("ALTER TABLE statistics.publish_throttles SET SCHEMA cms")
    execute("ALTER SCHEMA statistics RENAME TO analysis")
  end

  def down do
    execute("ALTER SCHEMA analysis RENAME TO statistics")
    execute("ALTER TABLE cms.publish_throttles SET SCHEMA statistics")
  end
end
