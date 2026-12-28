defmodule GroupherServer.Repo.Migrations.IndexUnclaimedWidgetUploads do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create(
      index(:asset_uploads, [:completed_at, :id],
        prefix: "cms",
        name: :asset_uploads_widget_cleanup_index,
        where: "submission_command_id IS NOT NULL AND state = 'completed'",
        concurrently: true
      )
    )
  end
end
