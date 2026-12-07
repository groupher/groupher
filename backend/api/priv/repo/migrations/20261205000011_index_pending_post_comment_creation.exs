defmodule GroupherServer.Repo.Migrations.IndexPendingPostCommentCreation do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create(
      index(:outbox_events, [:resource_id],
        prefix: "cms",
        name: :outbox_events_pending_post_comment_index,
        where: "event = 'comment.post_created' AND projections_applied_at IS NULL",
        concurrently: true
      )
    )
  end
end
