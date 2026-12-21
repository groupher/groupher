defmodule GroupherServer.Repo.Migrations.IndexInteractionRetention do
  use Ecto.Migration

  def change do
    create(
      index(:interaction_events, [:inserted_at, :id],
        prefix: "cms",
        name: :interaction_events_retention_index,
        where: "NOT wakeup_pending"
      )
    )

    create(
      index(
        :interaction_todos,
        [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref, :id],
        prefix: "cms",
        name: :interaction_todos_unfinished_target_index,
        where: "status IN ('pending', 'claimed', 'failed')"
      )
    )

    create(
      index(:interaction_consumer_progress, [:target_ref, :target_type],
        prefix: "cms",
        name: :interaction_progress_unfinished_target_index,
        where: "requested > applied OR status IN ('claimed', 'failed')"
      )
    )

    # Reconstruct target readiness for already-dispatched sources in this new model.
    # No legacy Fact, reaction count, or user history is copied.
    execute(
      """
      INSERT INTO cms.interaction_consumer_progress AS p (
        consumer, target_type, target_ref, type, emotion, scope_ref, requested,
        oldest_pending_at, available_at, inserted_at, updated_at
      )
      SELECT consumer, target_type, target_ref, type, emotion, scope_ref, 1,
        MIN(inserted_at), CURRENT_TIMESTAMP, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM cms.interaction_todos
      WHERE consumer = 'stats' AND status IN ('pending', 'claimed', 'failed')
      GROUP BY consumer, target_type, target_ref, type, emotion, scope_ref
      ON CONFLICT (consumer, target_type, target_ref, type, emotion, scope_ref)
      DO UPDATE SET requested = GREATEST(p.requested, p.applied + 1),
        oldest_pending_at = COALESCE(p.oldest_pending_at, EXCLUDED.oldest_pending_at)
      WHERE p.status <> 'terminated'
      """,
      "SELECT 1"
    )
  end
end
