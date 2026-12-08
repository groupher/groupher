defmodule GroupherServer.Repo.Migrations.CreateArticleHourlySnapshots do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  def up do
    alter table(:analysis_metric_events, prefix: "cms") do
      add(:total_after, :bigint)
      add(:interaction_revision, :bigint)
    end

    create(
      constraint(:analysis_metric_events, :paired_upvote_snapshot,
        prefix: "cms",
        check:
          "(total_after IS NULL AND interaction_revision IS NULL) OR (metric IN ('upvote_added', 'upvote_removed') AND total_after IS NOT NULL AND total_after >= 0 AND interaction_revision IS NOT NULL AND interaction_revision >= 0)"
      )
    )

    create(
      index(:analysis_metric_events, [:article_id, :occurred_at],
        prefix: "cms",
        where: "aggregated_at IS NULL AND total_after IS NOT NULL",
        name: :pending_article_snapshot_events
      )
    )

    create table(:article_hourly_snapshots, prefix: "cms") do
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:article_type, :string, null: false)
      add(:metric, :string, null: false)
      add(:bucket_started_at, :timestamptz, null: false)
      add(:pending_count, :bigint, null: false)
      add(:candidate_revision, :bigint, null: false)
      add(:candidate_total, :bigint, null: false)
      add(:conflict, :boolean, null: false, default: false)
      add(:interaction_revision, :bigint)
      add(:total_after, :bigint)
    end

    create(
      unique_index(
        :article_hourly_snapshots,
        [:article_id, :article_type, :metric, :bucket_started_at],
        prefix: "cms",
        name: :article_hourly_snapshot_series
      )
    )

    create(
      index(:article_hourly_snapshots, [:id],
        prefix: "cms",
        where: "pending_count > 0",
        name: :pending_article_hourly_snapshots
      )
    )

    create(index(:article_hourly_snapshots, [:bucket_started_at, :id], prefix: "cms"))

    create(
      constraint(:article_hourly_snapshots, :pending_snapshot_count,
        prefix: "cms",
        check: "pending_count >= 0"
      )
    )

    create table(:article_upvote_baselines, prefix: "cms", primary_key: false) do
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:article_type, :string, null: false)
      add(:observed_at, :timestamptz)
      add(:interaction_revision, :bigint)
      add(:total_after, :bigint)
    end

    create(
      index(:article_upvote_baselines, [:article_type, :article_id],
        prefix: "cms",
        where: "observed_at IS NULL",
        name: :unobserved_article_upvote_baselines
      )
    )

    flush()

    old_articles =
      from(a in "articles",
        where: a.thread in ["post", "blog", "doc", "changelog"],
        select: %{article_id: a.id, article_type: a.thread}
      )

    repo().insert_all("article_upvote_baselines", old_articles, prefix: "cms")
  end

  def down do
    drop(table(:article_upvote_baselines, prefix: "cms"))
    drop(table(:article_hourly_snapshots, prefix: "cms"))

    drop(
      index(:analysis_metric_events, [], prefix: "cms", name: :pending_article_snapshot_events)
    )

    drop(constraint(:analysis_metric_events, :paired_upvote_snapshot, prefix: "cms"))

    alter table(:analysis_metric_events, prefix: "cms") do
      remove(:interaction_revision)
      remove(:total_after)
    end
  end
end
