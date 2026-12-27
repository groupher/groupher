defmodule GroupherServer.Repo.Migrations.ExtendSubsPostTopics do
  @moduledoc "在现有订阅、条件和首次命中上增加隔离话题的身份与证据。"
  use Ecto.Migration

  @prefix "subs"
  @scope """
  (resource_scope_ref = 0 AND option_type = 'post_publication') OR
  (resource_scope_ref > 0 AND option_type IN ('post_comment', 'post_solution'))
  """
  @condition """
  ((option_type = 'post_publication' AND resource_scope_ref = 0 AND target_ref IS NULL)
   OR (option_type IN ('post_comment', 'post_solution') AND resource_scope_ref > 0
       AND target_ref IS NOT NULL))
  """
  @authority """
  ((authorization_type = 'public_post' AND resource_scope_ref = 0 AND resource_occurrence IS NULL)
   OR (authorization_type = 'public_post_resource' AND resource_scope_ref = scope_ref
       AND resource_occurrence IS NOT NULL AND btrim(resource_occurrence) <> ''))
  """

  def up do
    lock_tables()

    alter table(:conditions, prefix: @prefix) do
      add(:topic_query, :jsonb)
      add(:topic_digest, :binary)
      add(:topic_semantics, :text)
      add(:topic_disabled_at, :timestamptz)
    end

    create(unique_index(:conditions, [:id, :option_type], prefix: @prefix))

    alter table(:matches, prefix: @prefix) do
      add(:condition_option_type, :text)
      add(:topic_snapshot_id, :uuid)
      add(:topic_revision, :bigint)
      add(:topic_evidence, :jsonb)
    end

    execute("""
    UPDATE subs.matches AS m SET condition_option_type = c.option_type
    FROM subs.conditions AS c
    WHERE m.condition_id = c.id AND m.subscription_id = c.subscription_id
      AND m.community_ref = c.community_ref AND m.resource_scope_ref = c.resource_scope_ref
    """)

    execute("""
    ALTER TABLE subs.matches
      ALTER COLUMN condition_option_type SET NOT NULL,
      ADD CONSTRAINT subs_matches_condition_option
        FOREIGN KEY (condition_id, condition_option_type)
        REFERENCES subs.conditions (id, option_type)
    """)

    constraints(true)

    # 仅移除 JSON 字符串之外的排版空白，与 Search 的紧凑编码一致。
    create(
      constraint(:conditions, :subs_topic_query_size,
        prefix: @prefix,
        check: ~S"""
        octet_length(regexp_replace(
          topic_query::text, $pattern$("(?:[^"\\]|\\.)*")|[[:space:]]+$pattern$, $replacement$\1$replacement$, 'g'
        )) <= 32768
        """
      )
    )

    drop(unique_index(:conditions, [:subscription_id, :option_type], prefix: @prefix))

    create(
      unique_index(:conditions, [:subscription_id, :option_type],
        prefix: @prefix,
        where: "ended_at_boundary IS NULL AND option_type <> 'post_topic'"
      )
    )

    create(
      unique_index(:conditions, [:subscription_id, :topic_digest],
        prefix: @prefix,
        where: "ended_at_boundary IS NULL AND option_type = 'post_topic'"
      )
    )

    create(
      unique_index(:matches, [:condition_id, :scope_ref, :target_ref],
        prefix: @prefix,
        name: :subs_topic_first_match,
        where: "authorization_type = 'public_post_topic'"
      )
    )
  end

  def down do
    lock_tables()

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM subs.subscriptions WHERE option_type = 'post_topic')
         OR EXISTS (SELECT 1 FROM subs.conditions WHERE option_type = 'post_topic')
         OR EXISTS (SELECT 1 FROM subs.matches WHERE condition_option_type = 'post_topic')
         OR EXISTS (SELECT 1 FROM public.event_hub_events WHERE type = 'subs_post_topic_matched')
         OR EXISTS (SELECT 1 FROM cms.command_receipts WHERE command = 'subs.topic_update')
      THEN RAISE EXCEPTION 'subs topics rollback requires empty topic history';
      END IF;
    END
    $$
    """)

    drop(
      index(:matches, [:condition_id, :scope_ref, :target_ref],
        prefix: @prefix,
        name: :subs_topic_first_match
      )
    )

    drop(constraint(:conditions, :subs_topic_query_size, prefix: @prefix))
    constraints(false)
    execute("ALTER TABLE subs.matches DROP CONSTRAINT subs_matches_condition_option")

    alter table(:matches, prefix: @prefix) do
      remove(:condition_option_type)
      remove(:topic_snapshot_id)
      remove(:topic_revision)
      remove(:topic_evidence)
    end

    drop(unique_index(:conditions, [:id, :option_type], prefix: @prefix))
    drop(unique_index(:conditions, [:subscription_id, :option_type], prefix: @prefix))

    create(
      unique_index(:conditions, [:subscription_id, :option_type],
        prefix: @prefix,
        where: "ended_at_boundary IS NULL"
      )
    )

    alter table(:conditions, prefix: @prefix) do
      remove(:topic_query)
      remove(:topic_digest)
      remove(:topic_semantics)
      remove(:topic_disabled_at)
    end
  end

  defp lock_tables do
    execute("""
    LOCK TABLE subs.rule_domains, subs.subscriptions, subs.conditions, subs.condition_channels,
      subs.matches, public.event_hub_events, cms.command_receipts IN ACCESS EXCLUSIVE MODE
    """)
  end

  defp constraints(topics?) do
    scope =
      if topics? do
        @scope <> " OR (resource_scope_ref = 0 AND option_type = 'post_topic')"
      else
        @scope
      end

    topic_condition = """
    (option_type = 'post_topic' AND resource_scope_ref = 0 AND target_ref IS NULL
      AND topic_query IS NOT NULL AND jsonb_typeof(topic_query) = 'object'
      AND topic_digest IS NOT NULL AND octet_length(topic_digest) = 32
      AND topic_semantics IS NOT NULL AND btrim(topic_semantics) <> ''
      AND (topic_disabled_at IS NULL OR
        (ended_at_boundary IS NOT NULL AND topic_disabled_at = date_trunc('second', topic_disabled_at))))
    """

    condition =
      if topics? do
        """
        ((#{@condition} AND topic_query IS NULL AND topic_digest IS NULL
          AND topic_semantics IS NULL AND topic_disabled_at IS NULL)
        OR #{topic_condition})
        """
      else
        @condition
      end

    authority =
      if topics? do
        """
        ((#{@authority} AND topic_snapshot_id IS NULL AND topic_revision IS NULL
          AND topic_evidence IS NULL AND
          ((authorization_type = 'public_post' AND condition_option_type = 'post_publication')
          OR (authorization_type = 'public_post_resource'
              AND condition_option_type IN ('post_comment','post_solution'))))
        OR (authorization_type = 'public_post_topic' AND condition_option_type = 'post_topic'
          AND resource_scope_ref = 0 AND resource_occurrence IS NULL
          AND topic_snapshot_id IS NOT NULL AND topic_revision IS NOT NULL AND topic_revision > 0
          AND topic_evidence IS NOT NULL AND jsonb_typeof(topic_evidence) = 'object'
          AND octet_length(topic_evidence::text) <= 32768))
        """
      else
        @authority
      end

    drop(constraint(:subscriptions, :subs_subscription_scope, prefix: @prefix))
    create(constraint(:subscriptions, :subs_subscription_scope, prefix: @prefix, check: scope))

    drop(constraint(:conditions, :subs_conditions_valid, prefix: @prefix))

    create(
      constraint(:conditions, :subs_conditions_valid,
        prefix: @prefix,
        check: """
        id > 0 AND #{condition} AND active_period > 0 AND started_at_boundary > 0
        AND (ended_at_boundary IS NULL OR ended_at_boundary > started_at_boundary)
        AND ((ended_at_boundary IS NULL AND NOT paused AND active_from_boundary IS NOT NULL
             AND active_from_boundary >= started_at_boundary)
             OR ((ended_at_boundary IS NOT NULL OR paused) AND active_from_boundary IS NULL))
        """
      )
    )

    drop(constraint(:matches, :subs_matches_valid, prefix: @prefix))

    create(
      constraint(:matches, :subs_matches_valid,
        prefix: @prefix,
        check: """
        #{authority} AND scope_ref > 0
        AND recipient_id > 0 AND subscription_id > 0 AND condition_id > 0
        AND post_generation > 0 AND active_period > 0 AND channel_generation > 0
        AND subscription_revision > 0 AND btrim(community_ref) <> ''
        AND post_enabled_from_boundary BETWEEN 0 AND rule_boundary
        AND condition_start BETWEEN 1 AND rule_boundary
        AND channel_start BETWEEN 1 AND rule_boundary
        AND occurred_at = date_trunc('second', occurred_at)
        """
      )
    )
  end
end
