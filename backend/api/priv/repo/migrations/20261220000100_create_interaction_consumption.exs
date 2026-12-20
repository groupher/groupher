defmodule GroupherServer.Repo.Migrations.CreateInteractionConsumption do
  use Ecto.Migration

  def change do
    create table(:interaction_events, prefix: "cms", primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:operation_ref, :uuid, null: false)
      add(:suboperation_ref, :text, null: false)
      add(:target_type, :text, null: false)
      add(:stable_target_ref, :text, null: false)
      add(:article_thread, :text, null: false)
      add(:article_ref, :uuid)
      add(:binding_ref, :bigint)
      add(:community_ref, :bigint)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:action, :text, null: false)
      add(:fact_ref, :text, null: false)
      add(:identity_ref, :bigint)
      add(:author_user_ref, :bigint)
      add(:rule_version, :integer, null: false)
      add(:identity_erased_at, :timestamptz)
      add(:occurred_at, :timestamptz, null: false)
      add(:payload_version, :integer, null: false)
      add(:wakeup_pending, :boolean, null: false, default: true)
      add(:available_at, :timestamptz, null: false)
      timestamps()
    end

    create(unique_index(:interaction_events, [:operation_ref, :suboperation_ref], prefix: "cms"))

    create(
      index(:interaction_events, [:available_at, :id], prefix: "cms", where: "wakeup_pending")
    )

    create(index(:interaction_events, [:target_type, :stable_target_ref], prefix: "cms"))

    create(
      index(:interaction_events, [:identity_ref],
        prefix: "cms",
        where: "identity_ref IS NOT NULL"
      )
    )

    create(
      index(:interaction_events, [:author_user_ref],
        prefix: "cms",
        where: "author_user_ref IS NOT NULL"
      )
    )

    create(
      constraint(:interaction_events, :interaction_event_type_check,
        prefix: "cms",
        check:
          "target_type IN ('article', 'comment') AND type IN ('upvote', 'collect', 'emotion', 'maintenance') AND action IN ('add', 'remove', 'reconcile', 'terminate')"
      )
    )

    create(
      constraint(:interaction_events, :interaction_event_dimension_check,
        prefix: "cms",
        check:
          "(type = 'emotion' AND emotion <> '' AND emotion <> 'fixed' OR type <> 'emotion' AND emotion = 'fixed') AND (target_type <> 'comment' OR type <> 'collect') AND (type = 'maintenance') = (action IN ('reconcile', 'terminate')) AND rule_version > 0 AND payload_version > 0"
      )
    )

    create table(:interaction_todos, prefix: "cms") do
      add(
        :event_id,
        references(:interaction_events, prefix: "cms", type: :uuid, on_delete: :restrict),
        null: false
      )

      add(:consumer, :text, null: false)
      add(:subitem_ref, :text, null: false)
      add(:partition, :integer, null: false, default: 0)
      add(:target_type, :text, null: false)
      add(:target_ref, :text, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:scope_ref, :text, null: false)
      add(:status, :text, null: false, default: "pending")
      add(:available_at, :timestamptz, null: false)
      add(:attempts, :integer, null: false, default: 0)
      add(:generation, :bigint, null: false, default: 0)
      add(:lease_until, :timestamptz)
      add(:failure_reason, :text)
      add(:completed_at, :timestamptz)
      timestamps()
    end

    create(unique_index(:interaction_todos, [:consumer, :event_id, :subitem_ref], prefix: "cms"))

    create(
      index(
        :interaction_todos,
        [:consumer, :partition, :target_type, :target_ref, :type, :emotion, :id],
        prefix: "cms",
        name: :interaction_todos_pending_target_index,
        where: "status = 'pending'"
      )
    )

    create(
      index(:interaction_todos, [:consumer, :partition, :available_at, :id],
        prefix: "cms",
        where: "status = 'pending'"
      )
    )

    create(index(:interaction_todos, [:lease_until], prefix: "cms", where: "status = 'claimed'"))
    create(index(:interaction_todos, [:event_id], prefix: "cms"))

    create(
      constraint(:interaction_todos, :interaction_todo_state_check,
        prefix: "cms",
        check:
          "status IN ('pending', 'claimed', 'done', 'failed', 'terminated') AND attempts >= 0 AND generation >= 0"
      )
    )

    create table(:interaction_consumer_progress, prefix: "cms") do
      add(:consumer, :text, null: false)
      add(:target_type, :text, null: false)
      add(:target_ref, :text, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:scope_ref, :text, null: false)
      add(:requested, :bigint, null: false, default: 0)
      add(:applied, :bigint, null: false, default: 0)
      add(:oldest_pending_at, :timestamptz)
      add(:available_at, :timestamptz, null: false)
      add(:attempts, :integer, null: false, default: 0)
      add(:failure_generation, :bigint, null: false, default: 0)
      add(:failure_reason, :text)
      add(:claim_generation, :bigint, null: false, default: 0)
      add(:lease_until, :timestamptz)
      add(:status, :text, null: false, default: "pending")
      timestamps()
    end

    create(
      unique_index(
        :interaction_consumer_progress,
        [:consumer, :target_type, :target_ref, :type, :emotion, :scope_ref],
        prefix: "cms",
        name: :interaction_consumer_progress_target_index
      )
    )

    create(
      index(:interaction_consumer_progress, [:consumer, :oldest_pending_at, :id],
        prefix: "cms",
        name: :interaction_consumer_progress_pending_index,
        where: "status = 'pending' AND requested > applied"
      )
    )

    create(
      constraint(:interaction_consumer_progress, :interaction_progress_state_check,
        prefix: "cms",
        check:
          "requested >= applied AND applied >= 0 AND attempts >= 0 AND claim_generation >= 0 AND failure_generation >= 0 AND status IN ('pending', 'claimed', 'failed', 'terminated') AND (requested = applied OR oldest_pending_at IS NOT NULL)"
      )
    )

    create table(:interaction_publication_fences, prefix: "cms") do
      add(:target_type, :text, null: false)
      add(:target_ref, :text, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:latest_revision, :bigint, null: false, default: 0)
      add(:repair_required, :boolean, null: false, default: false)
      add(:deleted, :boolean, null: false, default: false)
      add(:deletion_revision, :bigint)
      timestamps()
    end

    create(
      unique_index(:interaction_publication_fences, [:target_type, :target_ref, :type, :emotion],
        prefix: "cms",
        name: :interaction_publication_fences_target_index
      )
    )

    create(
      constraint(:interaction_publication_fences, :interaction_fence_revision_check,
        prefix: "cms",
        check:
          "latest_revision >= 0 AND (NOT deleted AND deletion_revision IS NULL OR deleted AND deletion_revision IS NOT NULL AND deletion_revision <= latest_revision)"
      )
    )

    create table(:interaction_reaction_stats, prefix: "cms") do
      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all))

      add(
        :comment_id,
        references(:comments, prefix: "cms", type: :bigint, on_delete: :delete_all)
      )

      add(:target_type, :text, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:user_ids, :roaringbitmap64, null: false)
      add(:count, :bigint, null: false)
      add(:revision, :bigint, null: false)
      add(:published_at, :timestamptz, null: false)
    end

    create table(:interaction_member_previews, prefix: "cms") do
      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all))

      add(
        :comment_id,
        references(:comments, prefix: "cms", type: :bigint, on_delete: :delete_all)
      )

      add(:target_type, :text, null: false)
      add(:type, :text, null: false)
      add(:emotion, :text, null: false)
      add(:members, {:array, :bigint}, null: false, default: [])
      add(:revision, :bigint, null: false)
      add(:updated_at, :timestamptz, null: false)
    end

    for table <- [:interaction_reaction_stats, :interaction_member_previews] do
      create(
        unique_index(table, [:article_id, :type, :emotion],
          prefix: "cms",
          where: "article_id IS NOT NULL"
        )
      )

      create(
        unique_index(table, [:comment_id, :type, :emotion],
          prefix: "cms",
          where: "comment_id IS NOT NULL"
        )
      )

      create(
        constraint(table, :interaction_projection_target_check,
          prefix: "cms",
          check:
            "(target_type = 'article' AND article_id IS NOT NULL AND comment_id IS NULL OR target_type = 'comment' AND comment_id IS NOT NULL AND article_id IS NULL) AND (type = 'emotion' AND emotion <> '' AND emotion <> 'fixed' OR type IN ('upvote', 'collect') AND emotion = 'fixed') AND (target_type <> 'comment' OR type <> 'collect') AND revision > 0"
        )
      )
    end

    create(
      constraint(:interaction_reaction_stats, :interaction_stats_count_check,
        prefix: "cms",
        check: "count >= 0 AND count = rb64_cardinality(user_ids)"
      )
    )

    create(
      constraint(:interaction_member_previews, :interaction_preview_member_limit,
        prefix: "cms",
        check: "cardinality(members) <= 5"
      )
    )

    create(
      index(:interaction_reaction_stats, [:type, :emotion, :count, :article_id],
        prefix: "cms",
        where: "article_id IS NOT NULL"
      )
    )
  end
end
