defmodule GroupherServer.Repo.Migrations.IndexInteractionWakeupJobs do
  use Ecto.Migration

  def change do
    create(
      index(:oban_jobs, [:inserted_at],
        prefix: "public",
        name: :oban_interaction_wakeup_index,
        where:
          "queue IN ('interaction_dispatch','interaction_stats','interaction_preview','interaction_effects') AND state IN ('available','scheduled','executing','retryable')"
      )
    )
  end
end
