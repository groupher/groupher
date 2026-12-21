defmodule GroupherServer.Repo.Migrations.AddInteractionDailyGranularity do
  use Ecto.Migration

  def change do
    alter table(:analysis_interaction_hours, prefix: "cms") do
      add(:granularity, :text, default: "hour", null: false)
    end

    drop(
      index(:analysis_interaction_hours, [:article_id, :type, :emotion, :bucket_started_at],
        prefix: "cms",
        name: :analysis_interaction_hours_range_index
      )
    )

    create(
      unique_index(
        :analysis_interaction_hours,
        [:article_id, :type, :emotion, :bucket_started_at, :granularity],
        prefix: "cms",
        name: :analysis_interaction_hours_range_index
      )
    )

    create(
      index(:analysis_interaction_hours, [:bucket_started_at, :id],
        prefix: "cms",
        name: :analysis_interaction_hours_archive_index,
        where: "granularity = 'hour'"
      )
    )

    create(
      constraint(:analysis_interaction_hours, :analysis_interaction_granularity_check,
        prefix: "cms",
        check:
          "granularity IN ('hour','day') AND (granularity = 'hour' OR bucket_started_at = date_trunc('day', bucket_started_at AT TIME ZONE 'UTC') AT TIME ZONE 'UTC')"
      )
    )
  end
end
