defmodule GroupherServer.Repo.Migrations.IndexPendingPostVoteChanges do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    create(index(:outbox_events, [:resource_id], vote_changes()))
    drop(index(:outbox_events, [:resource_id], added_votes()))
  end

  def down do
    create(index(:outbox_events, [:resource_id], added_votes()))
    drop(index(:outbox_events, [:resource_id], vote_changes()))
  end

  defp vote_changes do
    [
      prefix: "cms",
      name: :outbox_events_pending_post_vote_changes_index,
      where:
        "event IN ('interaction.post_upvote_added', 'interaction.post_upvote_removed') AND projections_applied_at IS NULL",
      concurrently: true
    ]
  end

  defp added_votes do
    [
      prefix: "cms",
      name: :outbox_events_pending_post_upvote_index,
      where: "event = 'interaction.post_upvote_added' AND projections_applied_at IS NULL",
      concurrently: true
    ]
  end
end
