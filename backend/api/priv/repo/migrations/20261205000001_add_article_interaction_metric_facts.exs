defmodule GroupherServer.Repo.Migrations.AddArticleInteractionMetricFacts do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  def up do
    alter table(:analysis_metric_events, prefix: "cms") do
      add(:user_id, references(:users, prefix: "account", on_delete: :nilify_all))
      add(:participant_key, :uuid)
      add(:fact_id, :bigint)
      add(:emotion, :string)
    end

    create(
      index(:analysis_metric_events, [:user_id], prefix: "cms", where: "user_id IS NOT NULL")
    )

    drop(constraint(:analysis_metric_events, :paired_upvote_snapshot, prefix: "cms"))

    create(
      constraint(:analysis_metric_events, :paired_reaction_snapshot,
        prefix: "cms",
        check: """
        (total_after IS NULL AND interaction_revision IS NULL) OR
        (total_after IS NOT NULL AND total_after >= 0 AND interaction_revision IS NOT NULL AND
         interaction_revision >= 0 AND (metric IN ('upvote_added', 'upvote_removed') OR
         (metric IN ('emotion_added', 'emotion_removed') AND emotion IS NOT NULL)))
        """
      )
    )
  end

  def down do
    drop(constraint(:analysis_metric_events, :paired_reaction_snapshot, prefix: "cms"))
    flush()

    repo().update_all(
      from(e in "analysis_metric_events",
        prefix: "cms",
        where: e.metric in ["emotion_added", "emotion_removed"]
      ),
      set: [interaction_revision: nil, total_after: nil]
    )

    create(
      constraint(:analysis_metric_events, :paired_upvote_snapshot,
        prefix: "cms",
        check: """
        (total_after IS NULL AND interaction_revision IS NULL) OR (metric IN ('upvote_added', 'upvote_removed')
          AND total_after IS NOT NULL AND total_after >= 0 AND interaction_revision IS NOT NULL AND interaction_revision >= 0)
        """
      )
    )

    alter table(:analysis_metric_events, prefix: "cms") do
      remove(:emotion)
      remove(:fact_id)
      remove(:participant_key)
      remove(:user_id)
    end
  end
end
