defmodule GroupherServer.Repo.Migrations.ConstrainInteractionAnalysisLifecycle do
  use Ecto.Migration

  @tables [
    {:analysis_interaction_actions, :analysis_interaction_actions_article_fk},
    {:analysis_interaction_hours, :analysis_interaction_hours_article_fk},
    {:analysis_interaction_checkpoints, :analysis_interaction_checkpoints_article_fk},
    {:analysis_interaction_progress, :analysis_interaction_progress_article_fk}
  ]

  def change do
    # Enforce every new write and every future Article deletion. Existing
    # isolated experiment rows are retained; the fresh rollout has no historical data.
    for {table, constraint} <- @tables do
      execute(
        "ALTER TABLE cms.#{table} ADD CONSTRAINT #{constraint} FOREIGN KEY (article_id) REFERENCES cms.articles(id) ON DELETE CASCADE NOT VALID",
        "ALTER TABLE cms.#{table} DROP CONSTRAINT #{constraint}"
      )
    end
  end
end
