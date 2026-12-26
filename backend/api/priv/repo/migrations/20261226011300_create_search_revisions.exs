defmodule GroupherServer.Repo.Migrations.CreateSearchRevisions do
  use Ecto.Migration

  @prefix "cms"

  def up do
    create table(:search_revision_heads, prefix: @prefix, primary_key: false) do
      add(:target_type, :text, primary_key: true)
      add(:target_ref, :text, primary_key: true)
      add(:article_id, :uuid, null: false)
      add(:thread, :text, null: false)
      add(:revision, :bigint, null: false)
      add(:state, :text, null: false)
      add(:scope_epoch, :bigint, null: false)
      add(:last_operation_ref, :uuid, null: false)

      add(
        :scope_ref,
        references(:binding_instances, prefix: @prefix, type: :bigint, on_delete: :restrict)
      )

      add(:physical_binding_id, :bigint)
      add(:community_id, :bigint)
      add(:community_ref, :text)
      add(:opened_epoch, :bigint)
      add(:closed_epoch, :bigint)
      add(:closed_article_revision, :bigint)
      add(:close_reason, :text)
      add(:close_operation_ref, :uuid)
      timestamps()
    end

    create table(:search_revision_steps, prefix: @prefix, primary_key: false) do
      add(:target_type, :text, primary_key: true)
      add(:target_ref, :text, primary_key: true)
      add(:revision, :bigint, primary_key: true)
      add(:article_id, :uuid, null: false)
      add(:thread, :text, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:action, :text, null: false)
      add(:state, :text, null: false)
      add(:scope_epoch, :bigint, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:snapshot_id, :uuid)
      add(:body_version, :bigint)
      add(:body_hash, :text)
      add(:scope_ref, :bigint)
      add(:close_reason, :text)
      add(:closed_article_revision, :bigint)
      timestamps()
    end

    for table <- [:search_revision_heads, :search_revision_steps] do
      create(
        constraint(table, :"#{table}_identity_check",
          prefix: @prefix,
          check: """
          thread IN ('post','blog','doc','changelog') AND revision > 0 AND scope_epoch >= 0
          AND state IN ('live','withdrawn','deleted')
          AND ((target_type = 'article' AND target_ref = article_id::text)
            OR (target_type IN ('binding','comment') AND target_ref ~ '^[1-9][0-9]{0,18}$'
              AND target_ref::numeric <= 9223372036854775807))
          AND ((target_type = 'binding' AND scope_ref IS NOT NULL AND target_ref = scope_ref::text)
            OR (target_type <> 'binding' AND scope_ref IS NULL))
          AND ((target_type = 'binding' AND state = 'deleted' AND close_reason IS NOT NULL
            AND close_reason IN ('move','merge','unbind','purge')
            AND closed_article_revision IS NOT NULL AND closed_article_revision > 0)
            OR ((target_type <> 'binding' OR state <> 'deleted')
            AND close_reason IS NULL AND closed_article_revision IS NULL))
          """
        )
      )
    end

    create(
      constraint(:search_revision_heads, :search_revision_heads_scope_check,
        prefix: @prefix,
        check: """
        (target_type = 'binding' AND physical_binding_id IS NOT NULL AND physical_binding_id > 0
          AND community_id IS NOT NULL AND community_id > 0 AND community_ref IS NOT NULL AND btrim(community_ref) <> ''
          AND opened_epoch IS NOT NULL AND opened_epoch > 0 AND opened_epoch <= scope_epoch
          AND ((state = 'deleted' AND closed_epoch IS NOT NULL AND closed_epoch > opened_epoch
            AND closed_epoch = scope_epoch AND close_operation_ref = last_operation_ref AND close_operation_ref IS NOT NULL)
            OR (state <> 'deleted' AND closed_epoch IS NULL AND close_operation_ref IS NULL)))
        OR (target_type <> 'binding' AND physical_binding_id IS NULL AND community_id IS NULL
          AND community_ref IS NULL AND opened_epoch IS NULL AND closed_epoch IS NULL AND close_operation_ref IS NULL)
        """
      )
    )

    create(
      constraint(:search_revision_steps, :search_revision_steps_payload_check,
        prefix: @prefix,
        check: """
        action IN ('create','publish','edit','withdraw','restore','review','open','close','destroy','delete')
        AND (target_type <> 'comment' OR state = 'deleted'
          OR (body_version IS NOT NULL AND body_version > 0 AND body_hash IS NOT NULL AND body_hash ~ '^[0-9a-f]{64}$'))
        AND (target_type = 'comment' OR (body_version IS NULL AND body_hash IS NULL))
        AND (target_type = 'article' OR snapshot_id IS NULL)
        AND (target_type <> 'article' OR state <> 'live' OR snapshot_id IS NOT NULL)
        """
      )
    )

    create(
      unique_index(:search_revision_heads, [:scope_ref],
        prefix: @prefix,
        where: "scope_ref IS NOT NULL"
      )
    )

    create(
      index(:search_revision_heads, [:article_id, :target_type, :target_ref], prefix: @prefix)
    )

    create(
      unique_index(:search_revision_steps, [:target_type, :target_ref, :operation_ref],
        prefix: @prefix
      )
    )

    create(
      index(
        :search_revision_steps,
        [:article_id, :target_type, :target_ref, :scope_epoch, :revision],
        name: :search_revision_steps_history_index,
        prefix: @prefix
      )
    )
  end

  def down do
    # 与修订写入同序。锁持有至迁移事务结束，避免检查空表后并发提交。
    execute("""
    LOCK TABLE cms.search_revision_heads, cms.search_revision_steps
    IN ACCESS EXCLUSIVE MODE
    """)

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.search_revision_heads)
        OR EXISTS (SELECT 1 FROM cms.search_revision_steps)
      THEN RAISE EXCEPTION 'CMS search revision rollback requires empty tables';
      END IF;
    END
    $$
    """)

    drop(table(:search_revision_steps, prefix: @prefix))
    drop(table(:search_revision_heads, prefix: @prefix))
  end
end
