defmodule GroupherServer.Repo.Migrations.CreateSubsRuleDomains do
  @moduledoc "创建订阅规则域和本人选项存储。保留现有社区关系，不从关系推断任何选项或渠道。"
  use Ecto.Migration

  def up do
    execute("CREATE SCHEMA subs")

    create table(:rule_domains, prefix: "subs", primary_key: false) do
      add(:community_ref, :text, primary_key: true)
      add(:boundary, :bigint, null: false, default: 0)
      add(:post_generation, :bigint, null: false, default: 1)
      add(:post_enabled_from_boundary, :bigint)
      add(:retired_at, :timestamptz)
    end

    create(
      constraint(:rule_domains, :subs_rule_domains_valid,
        prefix: "subs",
        check: """
          btrim(community_ref) <> '' AND boundary >= 0 AND post_generation > 0
          AND (post_enabled_from_boundary IS NULL OR
               (retired_at IS NULL AND post_enabled_from_boundary BETWEEN 0 AND boundary))
        """
      )
    )

    create table(:subscriptions, prefix: "subs", primary_key: false) do
      add(:id, :bigint, primary_key: true, generated: "ALWAYS AS IDENTITY (NO CYCLE)")

      add(
        :community_ref,
        references(:rule_domains, prefix: "subs", column: :community_ref, type: :text),
        null: false
      )

      add(:user_id, :bigint, null: false)
      add(:revision, :bigint, null: false)
      add(:started_at_boundary, :bigint, null: false)
      add(:cancelled_at_boundary, :bigint)
    end

    create(
      constraint(:subscriptions, :subs_subscriptions_valid,
        prefix: "subs",
        check: """
          id > 0 AND user_id > 0 AND revision > 0 AND started_at_boundary > 0
          AND (cancelled_at_boundary IS NULL OR cancelled_at_boundary > started_at_boundary)
        """
      )
    )

    create(unique_index(:subscriptions, [:id, :community_ref], prefix: "subs"))

    create(
      unique_index(:subscriptions, [:user_id, :community_ref],
        prefix: "subs",
        where: "cancelled_at_boundary IS NULL"
      )
    )

    create(
      index(:subscriptions, [:community_ref, :id],
        prefix: "subs",
        where: "cancelled_at_boundary IS NULL"
      )
    )

    create(index(:subscriptions, [:user_id, :id], prefix: "subs"))

    create table(:conditions, prefix: "subs", primary_key: false) do
      add(:id, :bigint, primary_key: true, generated: "ALWAYS AS IDENTITY (NO CYCLE)")
      add(:community_ref, :text, null: false)

      add(
        :subscription_id,
        references(:subscriptions,
          prefix: "subs",
          type: :bigint,
          with: [community_ref: :community_ref]
        ),
        null: false
      )

      add(:option_type, :text, null: false)
      add(:started_at_boundary, :bigint, null: false)
      add(:ended_at_boundary, :bigint)
      add(:paused, :boolean, null: false, default: false)
      add(:active_period, :bigint, null: false)
      add(:active_from_boundary, :bigint)
    end

    create(
      constraint(:conditions, :subs_conditions_valid,
        prefix: "subs",
        check: """
          id > 0 AND option_type = 'post_publication' AND active_period > 0
          AND started_at_boundary > 0
          AND (ended_at_boundary IS NULL OR ended_at_boundary > started_at_boundary)
          AND ((ended_at_boundary IS NULL AND NOT paused AND active_from_boundary IS NOT NULL
               AND active_from_boundary >= started_at_boundary)
               OR ((ended_at_boundary IS NOT NULL OR paused) AND active_from_boundary IS NULL))
        """
      )
    )

    create(
      unique_index(:conditions, [:subscription_id, :option_type],
        prefix: "subs",
        where: "ended_at_boundary IS NULL"
      )
    )

    create(
      index(:conditions, [:community_ref, :option_type, :id, :active_period],
        prefix: "subs",
        where: "active_from_boundary IS NOT NULL",
        include: [:active_from_boundary, :subscription_id]
      )
    )

    create table(:condition_channels, prefix: "subs", primary_key: false) do
      add(:condition_id, references(:conditions, prefix: "subs", type: :bigint),
        primary_key: true
      )

      add(:channel_type, :text, primary_key: true)
      add(:generation, :bigint, null: false)
      add(:enabled_from_boundary, :bigint)
    end

    create(
      constraint(:condition_channels, :subs_condition_channels_valid,
        prefix: "subs",
        check: """
          channel_type = 'inbox' AND generation > 0
          AND (enabled_from_boundary IS NULL OR enabled_from_boundary > 0)
        """
      )
    )
  end

  def down do
    # 先锁定全部表。即使事务回滚后表为空，也不能重用已分配的关系和条件身份。
    execute("""
    LOCK TABLE subs.rule_domains, subs.subscriptions, subs.conditions, subs.condition_channels
    IN ACCESS EXCLUSIVE MODE
    """)

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM subs.rule_domains) OR EXISTS (SELECT 1 FROM subs.subscriptions)
        OR EXISTS (SELECT 1 FROM subs.conditions) OR EXISTS (SELECT 1 FROM subs.condition_channels)
        OR (SELECT is_called FROM subs.subscriptions_id_seq)
        OR (SELECT is_called FROM subs.conditions_id_seq)
      THEN RAISE EXCEPTION 'subs rollback requires empty tables and unused identities';
      END IF;
    END
    $$
    """)

    drop(table(:condition_channels, prefix: "subs"))
    drop(table(:conditions, prefix: "subs"))
    drop(table(:subscriptions, prefix: "subs"))
    drop(table(:rule_domains, prefix: "subs"))
    execute("DROP SCHEMA subs")
  end
end
