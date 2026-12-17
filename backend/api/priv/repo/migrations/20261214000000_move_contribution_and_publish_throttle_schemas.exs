defmodule GroupherServer.Repo.Migrations.MoveContributionAndPublishThrottleSchemas do
  use Ecto.Migration

  def up do
    # Press 也使用 analysis，保留现有表和授权。
    execute("CREATE SCHEMA IF NOT EXISTS analysis")
    execute("ALTER TABLE statistics.community_contributes SET SCHEMA analysis")
    execute("ALTER TABLE statistics.user_contributes SET SCHEMA analysis")
    execute("ALTER TABLE statistics.publish_throttles SET SCHEMA cms")
    execute("DROP SCHEMA statistics RESTRICT")
  end

  def down do
    execute("CREATE SCHEMA statistics")
    execute("ALTER TABLE cms.publish_throttles SET SCHEMA statistics")
    execute("ALTER TABLE analysis.user_contributes SET SCHEMA statistics")
    execute("ALTER TABLE analysis.community_contributes SET SCHEMA statistics")
  end
end
