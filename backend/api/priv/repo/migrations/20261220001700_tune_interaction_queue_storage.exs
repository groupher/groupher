defmodule GroupherServer.Repo.Migrations.TuneInteractionQueueStorage do
  use Ecto.Migration

  def change do
    # The named retention index has exactly the same key and predicate.
    drop(
      index(:interaction_events, [:inserted_at, :id],
        prefix: "cms",
        name: :interaction_events_inserted_at_id_index,
        where: "NOT wakeup_pending"
      )
    )

    # The unfinished-target index covers current target lookups, including scope_ref.
    drop(
      index(
        :interaction_todos,
        [:consumer, :partition, :target_type, :target_ref, :type, :emotion, :id],
        prefix: "cms",
        name: :interaction_todos_pending_target_index,
        where: "status = 'pending'"
      )
    )

    for table <- ["interaction_events", "interaction_todos"] do
      execute(
        "ALTER TABLE cms.#{table} SET (autovacuum_vacuum_scale_factor = 0.03, autovacuum_vacuum_threshold = 5000, autovacuum_analyze_scale_factor = 0.05, autovacuum_analyze_threshold = 5000)",
        "ALTER TABLE cms.#{table} RESET (autovacuum_vacuum_scale_factor, autovacuum_vacuum_threshold, autovacuum_analyze_scale_factor, autovacuum_analyze_threshold)"
      )
    end
  end
end
