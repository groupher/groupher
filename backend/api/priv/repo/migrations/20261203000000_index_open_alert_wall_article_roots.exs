defmodule GroupherServer.Repo.Migrations.IndexOpenAlertWallArticleRoots do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("""
    CREATE INDEX CONCURRENTLY alert_wall_items_open_article_root_idx
    ON alert_wall.items ((split_part(target_id, ':', 1) COLLATE "C"), id)
    WHERE owner = 'cms' AND target_type = 'article' AND status = 'open'
    """)
  end

  def down do
    execute("DROP INDEX CONCURRENTLY alert_wall.alert_wall_items_open_article_root_idx")
  end
end
