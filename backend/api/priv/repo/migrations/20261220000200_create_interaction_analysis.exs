defmodule GroupherServer.Repo.Migrations.CreateInteractionAnalysis do
  use Ecto.Migration

  def change do
    create table(:interaction_publications, prefix: "cms") do
      add(:target_type, :text, null: false)
      add(:target_ref, :text, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:revision, :bigint, null: false)
      add(:event_refs, {:array, :uuid}, null: false)
      add(:published_at, :timestamptz, null: false)
    end

    create(
      unique_index(
        :interaction_publications,
        [:target_type, :target_ref, :type, :emotion, :revision],
        prefix: "cms",
        name: :interaction_publications_revision_index
      )
    )

    create(
      constraint(:interaction_publications, :interaction_publication_revision_check,
        prefix: "cms",
        check: "revision > 0"
      )
    )

    create table(:analysis_interaction_actions, prefix: "cms", primary_key: false) do
      add(:event_id, :uuid, primary_key: true)
      add(:operation_ref, :uuid, null: false)
      add(:suboperation_ref, :text, null: false)
      add(:article_id, :uuid, null: false)
      add(:article_thread, :text, null: false)
      add(:target_type, :text, null: false)
      add(:target_ref, :text, null: false)
      add(:binding_ref, :bigint)
      add(:community_ref, :bigint)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:action, :text, null: false)
      add(:fact_ref, :text, null: false)
      add(:participant_key, :uuid)
      add(:rule_version, :integer, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:aggregated_at, :timestamptz)
      timestamps()
    end

    create(
      unique_index(:analysis_interaction_actions, [:operation_ref, :suboperation_ref],
        prefix: "cms"
      )
    )

    create(
      index(:analysis_interaction_actions, [:occurred_at, :event_id],
        prefix: "cms",
        where: "aggregated_at IS NULL"
      )
    )

    create(index(:analysis_interaction_actions, [:article_id, :occurred_at], prefix: "cms"))
    create(index(:analysis_interaction_actions, [:binding_ref, :occurred_at], prefix: "cms"))

    create table(:analysis_interaction_hours, prefix: "cms") do
      add(:article_id, :uuid, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:bucket_started_at, :timestamptz, null: false)
      add(:adds, :bigint, null: false, default: 0)
      add(:removes, :bigint, null: false, default: 0)
      add(:maintenance_delta, :bigint, null: false, default: 0)
      add(:net, :bigint, null: false, default: 0)
      timestamps()
    end

    create(
      unique_index(
        :analysis_interaction_hours,
        [:article_id, :type, :emotion, :bucket_started_at],
        prefix: "cms",
        name: :analysis_interaction_hours_range_index
      )
    )

    create(
      constraint(:analysis_interaction_hours, :analysis_interaction_hour_count_check,
        prefix: "cms",
        check: "adds >= 0 AND removes >= 0 AND net = adds - removes + maintenance_delta"
      )
    )

    create table(:analysis_interaction_checkpoints, prefix: "cms") do
      add(:article_id, :uuid, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:cutoff_at, :timestamptz, null: false)
      add(:total, :bigint, null: false)
      add(:generation, :bigint, null: false)
      timestamps()
    end

    create(
      unique_index(:analysis_interaction_checkpoints, [:article_id, :type, :emotion, :cutoff_at],
        prefix: "cms",
        name: :analysis_interaction_checkpoints_range_index
      )
    )

    create(
      constraint(:analysis_interaction_checkpoints, :analysis_interaction_checkpoint_value_check,
        prefix: "cms",
        check: "total >= 0 AND generation >= 0"
      )
    )

    create table(:analysis_interaction_progress, prefix: "cms") do
      add(:article_id, :uuid, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:published_until, :timestamptz)
      add(:calculating_until, :timestamptz)
      add(:dirty_from, :timestamptz)
      add(:generation, :bigint, null: false, default: 0)
      add(:cursor_at, :timestamptz)
      add(:failure_reason, :text)
      timestamps()
    end

    create(
      unique_index(:analysis_interaction_progress, [:article_id, :type, :emotion],
        prefix: "cms",
        name: :analysis_interaction_progress_target_index
      )
    )

    create(
      index(:analysis_interaction_progress, [:dirty_from],
        prefix: "cms",
        where: "dirty_from IS NOT NULL"
      )
    )

    create(
      constraint(:analysis_interaction_progress, :analysis_interaction_generation_check,
        prefix: "cms",
        check: "generation >= 0"
      )
    )
  end
end
