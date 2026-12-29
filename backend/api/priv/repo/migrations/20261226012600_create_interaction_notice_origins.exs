defmodule GroupherServer.Repo.Migrations.CreateInteractionNoticeOrigins do
  use Ecto.Migration

  @prefix "cms"
  @table :interaction_notice_origins

  def up do
    create table(@table, prefix: @prefix, primary_key: false) do
      add(:fact_ref, :text, primary_key: true)
      add(:event_id, :uuid, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:actor_id, :bigint)
      add(:recipient_id, :bigint)
      add(:type, :text, null: false)
      add(:target_type, :text, null: false)
      add(:stable_target_ref, :text, null: false)
      add(:article_ref, :uuid, null: false)
      add(:thread, :text, null: false)
      add(:scope_type, :text, null: false)
      add(:scope_ref, :bigint, null: false)
      add(:binding_ref, :bigint)
      add(:community_id, :bigint)
      add(:removed_at, :timestamptz)
      add(:remove_event_id, :uuid)
      add(:erased_at, :timestamptz)
      timestamps()
    end

    create(unique_index(@table, [:event_id], prefix: @prefix))

    create(
      unique_index(@table, [:remove_event_id],
        prefix: @prefix,
        where: "remove_event_id IS NOT NULL"
      )
    )

    create(index(@table, [:actor_id], prefix: @prefix, where: "actor_id IS NOT NULL"))
    create(index(@table, [:recipient_id], prefix: @prefix, where: "recipient_id IS NOT NULL"))

    create(
      index(@table, [:scope_ref, :recipient_id],
        prefix: @prefix,
        where: "scope_type = 'binding' AND erased_at IS NULL AND removed_at IS NULL"
      )
    )

    create(index(@table, [:target_type, :stable_target_ref], prefix: @prefix))

    create(
      constraint(@table, :interaction_notice_origin_scope,
        prefix: @prefix,
        check: """
        (scope_type = 'binding' AND scope_ref > 0 AND binding_ref IS NOT NULL
         AND binding_ref > 0 AND community_id IS NOT NULL AND community_id > 0)
        OR (scope_type = 'shared' AND scope_ref = 0 AND type = 'collect'
         AND binding_ref IS NULL AND community_id IS NULL)
        """
      )
    )

    create(
      constraint(@table, :interaction_notice_origin_identity,
        prefix: @prefix,
        check: """
        type IN ('upvote','collect') AND target_type IN ('article','comment')
        AND (target_type = 'article' OR type = 'upvote')
        AND fact_ref ~ ('^' || target_type || '_' || type || '/[1-9][0-9]{0,18}$')
        AND ((target_type = 'article' AND stable_target_ref = article_ref::text)
         OR (target_type = 'comment' AND stable_target_ref ~ '^[1-9][0-9]{0,18}$'))
        AND thread IN ('post','blog','changelog','doc','ticket')
        """
      )
    )

    create(
      constraint(@table, :interaction_notice_origin_terminal,
        prefix: @prefix,
        check: """
        ((erased_at IS NULL AND actor_id IS NOT NULL AND actor_id > 0
          AND recipient_id IS NOT NULL AND recipient_id > 0 AND actor_id <> recipient_id)
         OR (erased_at IS NOT NULL AND erased_at >= occurred_at AND actor_id IS NULL AND recipient_id IS NULL))
        AND ((remove_event_id IS NULL AND removed_at IS NULL)
         OR (remove_event_id IS NOT NULL AND removed_at IS NOT NULL AND removed_at >= occurred_at))
        """
      )
    )
  end

  def down do
    execute("LOCK TABLE cms.interaction_notice_origins IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.interaction_notice_origins) THEN
        RAISE EXCEPTION 'interaction notice origins must be empty before rollback';
      END IF;
    END
    $$;
    """)

    drop(table(@table, prefix: @prefix))
  end
end
