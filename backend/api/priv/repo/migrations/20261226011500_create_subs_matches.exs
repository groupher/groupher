defmodule GroupherServer.Repo.Migrations.CreateSubsMatches do
  @moduledoc "保存公开 Post 的原订阅依据及不可重绑定的关系身份。"
  use Ecto.Migration

  def up do
    create(unique_index(:subscriptions, [:id, :community_ref, :user_id], prefix: "subs"))
    create(unique_index(:conditions, [:id, :subscription_id, :community_ref], prefix: "subs"))

    create table(:matches, prefix: "subs", primary_key: false) do
      add(:match_ref, :uuid, primary_key: true)
      add(:community_ref, :text, null: false)
      add(:recipient_id, :bigint, null: false)

      add(
        :subscription_id,
        references(:subscriptions,
          prefix: "subs",
          type: :bigint,
          with: [community_ref: :community_ref, recipient_id: :user_id]
        ),
        null: false
      )

      add(
        :condition_id,
        references(:conditions,
          prefix: "subs",
          type: :bigint,
          with: [subscription_id: :subscription_id, community_ref: :community_ref]
        ),
        null: false
      )

      add(:authorization_type, :text, null: false)
      add(:scope_ref, :bigint, null: false)
      add(:target_ref, :uuid, null: false)
      add(:occurrence_ref, :uuid, null: false)
      add(:selection_ref, :uuid, null: false)
      add(:source_event_id, :uuid, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:rule_boundary, :bigint, null: false)
      add(:post_generation, :bigint, null: false)
      add(:post_enabled_from_boundary, :bigint, null: false)
      add(:active_period, :bigint, null: false)
      add(:channel_generation, :bigint, null: false)
      add(:condition_start, :bigint, null: false)
      add(:channel_start, :bigint, null: false)
      add(:subscription_revision, :bigint, null: false)
    end

    create(unique_index(:matches, [:condition_id, :scope_ref, :occurrence_ref], prefix: "subs"))
    create(index(:matches, [:subscription_id], prefix: "subs"))

    create(
      constraint(:matches, :subs_matches_valid,
        prefix: "subs",
        check: """
          authorization_type = 'public_post' AND scope_ref > 0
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

  def down do
    execute(
      "LOCK TABLE subs.rule_domains, subs.subscriptions, subs.conditions, subs.condition_channels, subs.matches IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM subs.matches)
        OR EXISTS (SELECT 1 FROM public.event_hub_events WHERE type = 'subs_match_created')
      THEN
        RAISE EXCEPTION 'subs matches rollback requires empty match history';
      END IF;
    END
    $$
    """)

    drop(table(:matches, prefix: "subs"))
    drop(unique_index(:conditions, [:id, :subscription_id, :community_ref], prefix: "subs"))
    drop(unique_index(:subscriptions, [:id, :community_ref, :user_id], prefix: "subs"))
  end
end
