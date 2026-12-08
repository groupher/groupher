defmodule GroupherServer.Repo.Migrations.CreateArticleDailyMetrics do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  @dimensions [
    :community_id,
    :binding_id,
    :article_type,
    :article_id,
    :bucket_started_at,
    :metric,
    :actor_type,
    :is_authenticated,
    :policy_version,
    :emotion
  ]
  def up do
    alter table(:article_hourly_metrics, prefix: "cms") do
      add(:emotion, :string, null: false, default: "")
    end

    drop(
      index(:article_hourly_metrics, [],
        prefix: "cms",
        name: :article_hourly_metrics_binding_dimension_index
      )
    )

    create(
      unique_index(:article_hourly_metrics, @dimensions,
        prefix: "cms",
        name: :article_hourly_metrics_binding_dimension_index
      )
    )

    create table(:article_daily_metrics, prefix: "cms") do
      add(:article_id, :uuid, null: false)
      add(:article_type, :string, null: false)

      add(:binding_id, references(:article_bindings, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:bucket_started_at, :timestamptz, null: false)
      add(:metric, :string, null: false)
      add(:emotion, :string, null: false, default: "")
      add(:actor_type, :string, null: false)
      add(:is_authenticated, :boolean, null: false)
      add(:policy_version, :integer, null: false)
      add(:value, :bigint, null: false)
      timestamps()
    end

    create(
      unique_index(:article_daily_metrics, @dimensions,
        prefix: "cms",
        name: :article_daily_metrics_binding_dimension_index
      )
    )

    create(index(:article_daily_metrics, [:binding_id, :bucket_started_at], prefix: "cms"))
    create(index(:article_daily_metrics, [:bucket_started_at, :id], prefix: "cms"))

    create table(:article_emotion_baselines, prefix: "cms", primary_key: false) do
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:article_type, :string, null: false)
      add(:observed_at, :timestamptz)
      add(:interaction_revision, :bigint)
      add(:totals, :map)
    end

    create(
      index(:article_emotion_baselines, [:article_type, :article_id],
        prefix: "cms",
        where: "observed_at IS NULL",
        name: :unobserved_article_emotion_baselines
      )
    )

    create table(:article_metric_coverage, prefix: "cms") do
      add(:archive_from, :timestamptz, null: false)
      add(:emotion_from, :timestamptz, null: false)
    end

    flush()

    old =
      from(a in "articles",
        where: a.thread in ["post", "blog", "doc", "changelog"],
        select: %{article_id: a.id, article_type: a.thread}
      )

    repo().insert_all("article_emotion_baselines", old, prefix: "cms")
    now = DateTime.utc_now(:second)

    months =
      Application.get_env(:groupher_server, GroupherServer.Analysis.Config, [])[
        :hourly_metric_retention_months
      ] || 13

    repo().insert_all(
      "article_metric_coverage",
      [%{id: 1, archive_from: DateTime.shift(now, month: -months), emotion_from: now}],
      prefix: "cms"
    )
  end

  def down do
    raise "恢复迁移前的应用与数据库备份，避免按表情拆分的既有计数丢失"
  end
end
