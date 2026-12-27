defmodule GroupherServer.Repo.Migrations.ExtendSubsPostResources do
  @moduledoc "在原订阅、条件与命中中增加公开 Post 的限定范围和发生身份。"
  use Ecto.Migration

  @subscription_scope [:id, :resource_scope_ref, :option_type]
  @condition_scope [:id, :resource_scope_ref]
  @active "cancelled_at_boundary IS NULL"

  def up do
    lock_tables()

    alter table(:subscriptions, prefix: "subs") do
      add(:resource_scope_ref, :bigint, null: false, default: 0)
      add(:option_type, :text, null: false, default: "post_publication")
    end

    create(
      constraint(:subscriptions, :subs_subscription_scope,
        prefix: "subs",
        check: """
        (resource_scope_ref = 0 AND option_type = 'post_publication') OR
        (resource_scope_ref > 0 AND option_type IN ('post_comment', 'post_solution'))
        """
      )
    )

    create(unique_index(:subscriptions, @subscription_scope, prefix: "subs"))

    create(
      unique_index(:subscriptions, [:user_id, :community_ref, :resource_scope_ref, :option_type],
        prefix: "subs",
        name: :subs_current_selection,
        where: @active
      )
    )

    drop(unique_index(:subscriptions, [:user_id, :community_ref], prefix: "subs"))

    alter table(:conditions, prefix: "subs") do
      add(:resource_scope_ref, :bigint, null: false, default: 0)
      add(:target_ref, :uuid)
    end

    execute("""
    ALTER TABLE subs.conditions ADD CONSTRAINT subs_conditions_resource_scope
      FOREIGN KEY (subscription_id, resource_scope_ref, option_type)
      REFERENCES subs.subscriptions (id, resource_scope_ref, option_type)
    """)

    create(unique_index(:conditions, @condition_scope, prefix: "subs"))
    condition_constraint(true)

    create(
      index(:conditions, [:resource_scope_ref, :option_type, :id],
        prefix: "subs",
        where: "active_from_boundary IS NOT NULL AND resource_scope_ref > 0",
        include: [:target_ref, :subscription_id, :active_from_boundary]
      )
    )

    alter table(:matches, prefix: "subs") do
      add(:resource_scope_ref, :bigint, null: false, default: 0)
      add(:resource_occurrence, :text)
    end

    execute("""
    ALTER TABLE subs.matches ADD CONSTRAINT subs_matches_resource_scope
      FOREIGN KEY (condition_id, resource_scope_ref)
      REFERENCES subs.conditions (id, resource_scope_ref)
    """)

    create(
      unique_index(:matches, [:condition_id, :scope_ref, :resource_occurrence],
        prefix: "subs",
        where: "resource_occurrence IS NOT NULL"
      )
    )

    match_constraint(true)
  end

  def down do
    lock_tables()

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM subs.subscriptions WHERE resource_scope_ref > 0)
        OR EXISTS (SELECT 1 FROM subs.conditions WHERE resource_scope_ref > 0)
        OR EXISTS (SELECT 1 FROM subs.matches WHERE resource_scope_ref > 0)
        OR EXISTS (SELECT 1 FROM public.event_hub_events WHERE type = 'subs_post_resource_matched')
      THEN
        RAISE EXCEPTION 'subs Post resources rollback requires empty resource history';
      END IF;
    END
    $$
    """)

    match_constraint(false)
    execute("ALTER TABLE subs.matches DROP CONSTRAINT subs_matches_resource_scope")

    alter table(:matches, prefix: "subs") do
      remove(:resource_occurrence)
      remove(:resource_scope_ref)
    end

    condition_constraint(false)
    execute("ALTER TABLE subs.conditions DROP CONSTRAINT subs_conditions_resource_scope")

    alter table(:conditions, prefix: "subs") do
      remove(:target_ref)
      remove(:resource_scope_ref)
    end

    create(
      unique_index(:subscriptions, [:user_id, :community_ref], prefix: "subs", where: @active)
    )

    alter table(:subscriptions, prefix: "subs") do
      remove(:option_type)
      remove(:resource_scope_ref)
    end
  end

  defp lock_tables do
    execute("""
    LOCK TABLE subs.rule_domains, subs.subscriptions, subs.conditions, subs.condition_channels,
      subs.matches, public.event_hub_events IN ACCESS EXCLUSIVE MODE
    """)
  end

  defp condition_constraint(resource?) do
    option =
      if resource? do
        """
        ((option_type = 'post_publication' AND resource_scope_ref = 0 AND target_ref IS NULL)
         OR (option_type IN ('post_comment', 'post_solution') AND resource_scope_ref > 0
             AND target_ref IS NOT NULL))
        """
      else
        "option_type = 'post_publication'"
      end

    drop(constraint(:conditions, :subs_conditions_valid, prefix: "subs"))

    create(
      constraint(:conditions, :subs_conditions_valid,
        prefix: "subs",
        check: """
        id > 0 AND #{option} AND active_period > 0 AND started_at_boundary > 0
        AND (ended_at_boundary IS NULL OR ended_at_boundary > started_at_boundary)
        AND ((ended_at_boundary IS NULL AND NOT paused AND active_from_boundary IS NOT NULL
             AND active_from_boundary >= started_at_boundary)
             OR ((ended_at_boundary IS NOT NULL OR paused) AND active_from_boundary IS NULL))
        """
      )
    )
  end

  defp match_constraint(resource?) do
    authority =
      if resource? do
        """
        ((authorization_type = 'public_post' AND resource_scope_ref = 0 AND resource_occurrence IS NULL)
         OR (authorization_type = 'public_post_resource' AND resource_scope_ref = scope_ref
             AND resource_occurrence IS NOT NULL AND btrim(resource_occurrence) <> ''))
        """
      else
        "authorization_type = 'public_post'"
      end

    drop(constraint(:matches, :subs_matches_valid, prefix: "subs"))

    create(
      constraint(:matches, :subs_matches_valid,
        prefix: "subs",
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
