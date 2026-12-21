defmodule GroupherServer.Repo.Migrations.SeparateInteractionSearchGenerations do
  use Ecto.Migration

  def change do
    alter table(:interaction_consumer_progress, prefix: "cms") do
      add(:source_revision, :bigint, null: false, default: 0)
    end

    # Re-register the desired revision for search progress in the new Interaction
    # model. A previously scheduled reconciliation must not hide a publication.
    execute(
      """
      UPDATE cms.interaction_consumer_progress p
      SET source_revision = COALESCE(s.revision, 0),
          requested = p.requested + 1,
          oldest_pending_at = COALESCE(p.oldest_pending_at, CURRENT_TIMESTAMP)
      FROM cms.interaction_reaction_stats s
      WHERE p.consumer = 'search' AND p.status <> 'terminated'
        AND p.target_type = s.target_type AND p.target_ref = s.article_id::text
        AND p.type = s.type AND p.emotion = s.emotion
      """,
      "SELECT 1"
    )
  end
end
