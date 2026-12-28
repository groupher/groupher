defmodule GroupherServer.Repo.Migrations.ExtendSubsPostReference do
  @moduledoc "为公开 Post 新增引用实例增加独立订阅条件。"
  use Ecto.Migration

  @prefix "subs"
  @authority """
  ((authorization_type = 'public_post' AND resource_scope_ref = 0 AND resource_occurrence IS NULL)
   OR (authorization_type = 'public_post_resource' AND resource_scope_ref = scope_ref
       AND resource_occurrence IS NOT NULL AND btrim(resource_occurrence) <> ''))
  """

  def up, do: constraints(true)
  def down, do: constraints(false)

  defp constraints(reference?) do
    options =
      if reference?,
        do: "'post_comment', 'post_solution', 'ticket_activity', 'doc_release', 'post_reference'",
        else: "'post_comment', 'post_solution', 'ticket_activity', 'doc_release'"

    scope = """
    (resource_scope_ref = 0 AND option_type IN ('post_publication', 'post_topic')) OR
    (resource_scope_ref > 0 AND option_type IN (#{options}))
    """

    base_condition = """
    ((option_type = 'post_publication' AND resource_scope_ref = 0 AND target_ref IS NULL)
      OR (option_type IN (#{options}) AND resource_scope_ref > 0 AND target_ref IS NOT NULL))
    """

    topic_condition = """
    (option_type = 'post_topic' AND resource_scope_ref = 0 AND target_ref IS NULL
      AND topic_query IS NOT NULL AND jsonb_typeof(topic_query) = 'object'
      AND topic_digest IS NOT NULL AND octet_length(topic_digest) = 32
      AND topic_semantics IS NOT NULL AND btrim(topic_semantics) <> ''
      AND (topic_disabled_at IS NULL OR
        (ended_at_boundary IS NOT NULL AND topic_disabled_at = date_trunc('second', topic_disabled_at))))
    """

    condition = """
    ((#{base_condition} AND topic_query IS NULL AND topic_digest IS NULL
      AND topic_semantics IS NULL AND topic_disabled_at IS NULL)
    OR #{topic_condition})
    """

    authority = """
    ((#{@authority} AND topic_snapshot_id IS NULL AND topic_revision IS NULL
      AND topic_evidence IS NULL AND
      ((authorization_type = 'public_post' AND condition_option_type = 'post_publication')
      OR (authorization_type = 'public_post_resource' AND condition_option_type IN (#{options}))))
    OR (authorization_type = 'public_post_topic' AND condition_option_type = 'post_topic'
      AND resource_scope_ref = 0 AND resource_occurrence IS NULL
      AND topic_snapshot_id IS NOT NULL AND topic_revision IS NOT NULL AND topic_revision > 0
      AND topic_evidence IS NOT NULL AND jsonb_typeof(topic_evidence) = 'object'
      AND octet_length(topic_evidence::text) <= 32768))
    """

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
