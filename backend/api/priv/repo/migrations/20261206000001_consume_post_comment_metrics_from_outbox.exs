defmodule GroupherServer.Repo.Migrations.ConsumePostCommentMetricsFromOutbox do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  @prefix "cms"
  @metric_tables [:article_hourly_metrics, :article_daily_metrics]

  def up do
    alter table(:outbox_events, prefix: @prefix) do
      add(:analysis_applied_at, :timestamptz)
    end

    create(
      index(:outbox_events, [:inserted_at, :id],
        prefix: @prefix,
        name: :pending_post_comment_analysis,
        where:
          "event = 'comment.post_created' AND analysis_applied_at IS NULL AND data ->> 'binding_id' IS NOT NULL"
      )
    )

    # Binding IDs are historical dimensions. Reads still authorize a live binding.
    for table_name <- @metric_tables do
      drop(constraint(table_name, "#{table_name}_binding_id_fkey", prefix: @prefix))
    end

    # Hourly metrics already reference the Article directly. Daily history
    # used the binding cascade and also has to follow physical Article deletion.
    create(index(:article_daily_metrics, [:article_id], prefix: @prefix))

    alter table(:article_daily_metrics, prefix: @prefix) do
      modify(
        :article_id,
        references(:articles, prefix: @prefix, type: :uuid, on_delete: :delete_all),
        from: :uuid,
        null: false
      )
    end
  end

  def down do
    pending =
      from(e in "outbox_events",
        prefix: ^@prefix,
        where:
          e.event == "comment.post_created" and
            fragment("? ->> 'binding_id' IS NOT NULL", e.data) and
            (is_nil(e.analysis_applied_at) or is_nil(e.projections_applied_at))
      )

    if repo().exists?(pending) do
      raise "回退前须排空顶层 Post 评论的审核投递与 Analysis 待办"
    end

    for table_name <- @metric_tables do
      alter table(table_name, prefix: @prefix) do
        modify(
          :binding_id,
          references(:article_bindings, prefix: @prefix, on_delete: :delete_all),
          from: :bigint,
          null: false
        )
      end
    end

    drop(
      constraint(:article_daily_metrics, :article_daily_metrics_article_id_fkey, prefix: @prefix)
    )

    drop(index(:article_daily_metrics, [:article_id], prefix: @prefix))

    drop(index(:outbox_events, [], name: :pending_post_comment_analysis, prefix: @prefix))

    alter table(:outbox_events, prefix: @prefix) do
      remove(:analysis_applied_at)
    end
  end
end
