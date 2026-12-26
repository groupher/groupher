defmodule GroupherServer.Repo.Migrations.CreateMessageFacts do
  @moduledoc """
  MSG1.2 保存规范发生、依据和展示归属，现役消息读写仍由原表承担。
  """

  use Ecto.Migration

  @prefix "messaging"
  @scope [:recipient_id, :scope_type, :scope_ref]
  @scope_fk [recipient_id: :recipient_id, scope_type: :scope_type, scope_ref: :scope_ref]
  @uuid_pattern "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
  @tables ~w(read_receipts notice_deliveries notice_waits unread_summaries message_members messages notice_reasons notice_facts)a

  def up do
    create_facts()
    create_reasons()
    create_messages()
    create_members()
    create_summaries()
    create_waits()
    create_deliveries()
    create_read_receipts()
  end

  def down do
    for name <- @tables do
      execute("LOCK TABLE messaging.#{name} IN ACCESS EXCLUSIVE MODE")
    end

    for name <- @tables do
      execute("""
      DO $$
      BEGIN
        IF EXISTS (SELECT 1 FROM messaging.#{name}) THEN
          RAISE EXCEPTION 'message storage is not empty: #{name}';
        END IF;
      END
      $$
      """)
    end

    for name <- @tables do
      drop(table(name, prefix: @prefix))
    end
  end

  defp create_facts do
    create table(:notice_facts, prefix: @prefix) do
      add(:recipient_id, recipient(), null: false)
      add(:scope_type, :string, size: 16, null: false)
      add(:scope_ref, :bigint, null: false)
      add(:occurrence_type, :string, size: 32, null: false)
      add(:occurrence_ref, :text, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:withdrawn_at, :timestamptz)
      add(:revision, :bigint, null: false, default: 1)
      add(:retain_until, :timestamptz)
      timestamps()
    end

    check(:notice_facts, :notice_facts_scope_check, """
    (scope_type IN ('none', 'shared') AND scope_ref = 0)
    OR (scope_type IN ('binding', 'community') AND scope_ref > 0)
    """)

    check(:notice_facts, :notice_facts_occurrence_check, """
    occurrence_type IN ('publication', 'edit', 'comment', 'interaction',
      'follow', 'request', 'ticket', 'resource_change')
    AND octet_length(occurrence_ref) <= 128 AND occurrence_ref ~ '^[A-Za-z0-9][A-Za-z0-9_./:-]*$'
    AND lower(occurrence_ref) <> 'unknown' AND revision > 0
    AND (occurrence_type NOT IN ('publication', 'edit') OR occurrence_ref ~ '#{@uuid_pattern}')
    AND (occurrence_type NOT IN ('comment', 'follow') OR
      (occurrence_ref ~ '^[1-9][0-9]{0,18}$' AND
        (octet_length(occurrence_ref) < 19 OR occurrence_ref COLLATE "C" <= '9223372036854775807')))
    """)

    create(
      unique_index(:notice_facts, @scope ++ [:occurrence_type, :occurrence_ref],
        prefix: @prefix,
        name: :notice_facts_identity_index
      )
    )

    create(
      unique_index(:notice_facts, [:id | @scope],
        prefix: @prefix,
        name: :notice_facts_owner_index
      )
    )
  end

  defp create_reasons do
    create table(:notice_reasons, prefix: @prefix) do
      add(:notice_id, reference(:notice_facts), null: false)
      add(:type, :string, size: 32, null: false)
      add(:instance_ref, :text, null: false)
      add(:source_revision, :bigint, null: false)
      add(:role_state, :string, size: 12, null: false)
      add(:authorization_state, :string, size: 12, null: false)
      add(:inbox_generation, :bigint)
      add(:email_generation, :bigint)
      add(:confirmed_at, :timestamptz)
      add(:revoked_at, :timestamptz)
      add(:retain_until, :timestamptz)
      timestamps()
    end

    check(:notice_reasons, :notice_reasons_identity_check, """
    type IN ('mention', 'reply', 'comment', 'subscription', 'upvote', 'collect',
      'follow', 'request', 'publication', 'ticket')
    AND octet_length(instance_ref) <= 160 AND instance_ref ~ '^[A-Za-z0-9][A-Za-z0-9_./:-]*$'
    AND lower(instance_ref) <> 'unknown' AND source_revision > 0
    AND (type <> 'mention' OR instance_ref ~ '#{@uuid_pattern}')
    AND (type <> 'follow' OR
      (instance_ref ~ '^[1-9][0-9]{0,18}$' AND
        (octet_length(instance_ref) < 19 OR instance_ref COLLATE "C" <= '9223372036854775807')))
    AND role_state = 'proven'
    AND authorization_state IN ('unknown', 'allowed', 'denied')
    AND (inbox_generation IS NULL OR inbox_generation > 0)
    AND (email_generation IS NULL OR email_generation > 0)
    """)

    create(unique_index(:notice_reasons, [:notice_id, :type, :instance_ref], prefix: @prefix))
    create(unique_index(:notice_reasons, [:id, :notice_id], prefix: @prefix))
    create(index(:notice_reasons, [:type, :instance_ref, :notice_id], prefix: @prefix))
  end

  defp create_messages do
    create table(:messages, prefix: @prefix) do
      add(:recipient_id, recipient(), null: false)
      add(:scope_type, :string, size: 16, null: false)
      add(:scope_ref, :bigint, null: false)
      add(:shape, :string, size: 8, null: false)
      add(:stream, :string, size: 16, null: false)
      add(:activity_at, :timestamptz)
      add(:visible, :boolean, null: false, default: false)
      add(:unread, :boolean, null: false, default: false)
      add(:revision, :bigint, null: false, default: 1)
      add(:single_notice_id, reference(:notice_facts, @scope_fk))
      add(:read_at, :timestamptz)
      add(:group_type, :string, size: 16)
      add(:target_type, :string, size: 16)
      add(:target_ref, :text)
      add(:latest_generation, :bigint)
      add(:read_through, :bigint)
      add(:closed_at, :timestamptz)
      timestamps()
    end

    check(:messages, :messages_scope_check, """
    (scope_type IN ('none', 'shared') AND scope_ref = 0)
    OR (scope_type IN ('binding', 'community') AND scope_ref > 0)
    """)

    check(:messages, :messages_state_check, """
    stream IN ('mention', 'notification') AND revision > 0
    AND (NOT visible OR activity_at IS NOT NULL)
    AND (NOT unread OR (visible AND read_at IS NULL AND closed_at IS NULL))
    """)

    check(:messages, :messages_shape_check, """
    (shape = 'single' AND single_notice_id IS NOT NULL
      AND group_type IS NULL AND target_type IS NULL AND target_ref IS NULL
      AND latest_generation IS NULL AND read_through IS NULL AND closed_at IS NULL)
    OR (shape = 'group' AND stream = 'notification' AND single_notice_id IS NULL
      AND read_at IS NULL AND group_type IS NOT NULL AND target_type IS NOT NULL
      AND target_ref IS NOT NULL AND octet_length(target_ref) <= 64 AND target_ref ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$'
      AND lower(target_ref) <> 'unknown'
      AND ((group_type = 'comment' AND target_type = 'article')
        OR (group_type = 'reply' AND target_type = 'comment')
        OR (group_type = 'follow' AND target_type = 'user')
        OR (group_type IN ('upvote', 'collect') AND target_type IN ('article', 'comment')))
      AND latest_generation IS NOT NULL AND read_through IS NOT NULL
      AND read_through BETWEEN 0 AND latest_generation
      AND (NOT unread OR read_through < latest_generation))
    """)

    create(
      unique_index(:messages, [:single_notice_id],
        prefix: @prefix,
        where: "single_notice_id IS NOT NULL"
      )
    )

    create(unique_index(:messages, [:id, :single_notice_id], prefix: @prefix))

    create(
      unique_index(:messages, [:id | @scope] ++ [:shape],
        prefix: @prefix,
        name: :messages_owner_shape_index
      )
    )

    create(
      unique_index(:messages, @scope ++ [:group_type, :target_type, :target_ref],
        prefix: @prefix,
        name: :messages_open_group_index,
        where: "shape = 'group' AND closed_at IS NULL"
      )
    )

    create(
      index(:messages, [:recipient_id, :stream, "activity_at DESC", "id DESC"],
        prefix: @prefix,
        name: :messages_inbox_cursor_index,
        where: "visible"
      )
    )
  end

  defp create_members do
    create table(:message_members, prefix: @prefix) do
      add(:notice_id, reference(:notice_facts, @scope_fk), null: false)
      add(:message_id, reference(:messages, @scope_fk ++ [shape: :shape]), null: false)
      add(:recipient_id, :bigint, null: false)
      add(:scope_type, :string, size: 16, null: false)
      add(:scope_ref, :bigint, null: false)
      add(:shape, :string, size: 8, null: false)
      add(:single_notice_id, :bigint)
      add(:generation, :bigint)

      add(
        :actor_id,
        references(:users, prefix: "accounts", type: :bigint, on_delete: :nilify_all)
      )

      add(:occurred_at, :timestamptz, null: false)
      add(:active, :boolean, null: false, default: true)
      add(:visible, :boolean, null: false, default: true)
      add(:withdrawn_at, :timestamptz)
      timestamps()
    end

    execute("""
    ALTER TABLE messaging.message_members
      ADD CONSTRAINT message_members_single_fkey FOREIGN KEY (message_id, single_notice_id)
      REFERENCES messaging.messages (id, single_notice_id) ON DELETE RESTRICT
    """)

    check(:message_members, :message_members_shape_check, """
    (shape = 'single' AND generation IS NULL AND single_notice_id IS NOT NULL
      AND single_notice_id = notice_id)
    OR (shape = 'group' AND generation IS NOT NULL AND generation > 0
      AND single_notice_id IS NULL)
    """)

    check(:message_members, :message_members_activity_check, """
    (active OR NOT visible) AND (withdrawn_at IS NULL OR NOT active)
    """)

    create(
      unique_index(:message_members, [:notice_id],
        prefix: @prefix,
        name: :message_members_one_active_index,
        where: "active"
      )
    )

    create(unique_index(:message_members, [:message_id, :notice_id], prefix: @prefix))

    create(
      unique_index(:message_members, [:message_id, :generation],
        prefix: @prefix,
        where: "generation IS NOT NULL"
      )
    )

    create(index(:message_members, [:notice_id], prefix: @prefix))

    create(
      index(:message_members, [:message_id, :actor_id, :generation],
        prefix: @prefix,
        where: "actor_id IS NOT NULL"
      )
    )

    create(index(:message_members, [:actor_id], prefix: @prefix, where: "actor_id IS NOT NULL"))

    create(
      index(:message_members, [:message_id, "occurred_at DESC", "notice_id DESC"],
        prefix: @prefix,
        name: :message_members_visible_activity_index,
        where: "active AND visible"
      )
    )
  end

  defp create_summaries do
    create table(:unread_summaries, prefix: @prefix, primary_key: false) do
      add(:recipient_id, recipient(), primary_key: true)
      add(:stream, :string, size: 16, primary_key: true)
      add(:visible_unread_count, :bigint, null: false, default: 0)
      add(:revision, :bigint, null: false, default: 1)
      timestamps()
    end

    check(:unread_summaries, :unread_summaries_state_check, """
    stream IN ('mention', 'notification') AND visible_unread_count >= 0 AND revision > 0
    """)
  end

  defp create_waits do
    create table(:notice_waits, prefix: @prefix) do
      add(:notice_id, reference(:notice_facts, @scope_fk), null: false)
      add(:recipient_id, :bigint, null: false)
      add(:scope_type, :string, size: 16, null: false)
      add(:scope_ref, :bigint, null: false)
      add(:reason_id, reference(:notice_reasons, notice_id: :notice_id))
      add(:channel, :string, size: 12, null: false)
      add(:state, :string, size: 16, null: false)
      add(:due_at, :timestamptz)
      add(:generation, :bigint, null: false, default: 1)
      add(:target_type, :string, size: 16, null: false)
      add(:target_ref, :text, null: false)
      add(:expires_at, :timestamptz)
      timestamps()
    end

    check(:notice_waits, :notice_waits_state_check, """
    channel IN ('inbox', 'email') AND generation > 0
    AND state IN ('pending', 'suspended', 'isolated')
    AND (state <> 'pending' OR due_at IS NOT NULL)
    AND target_type IN ('article', 'comment', 'ticket', 'user', 'request')
    AND octet_length(target_ref) <= 64 AND target_ref ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$' AND lower(target_ref) <> 'unknown'
    """)

    create(
      unique_index(:notice_waits, [:notice_id, :channel],
        prefix: @prefix,
        name: :notice_waits_fact_index,
        where: "reason_id IS NULL"
      )
    )

    create(
      unique_index(:notice_waits, [:notice_id, :reason_id, :channel],
        prefix: @prefix,
        name: :notice_waits_reason_index,
        where: "reason_id IS NOT NULL"
      )
    )

    create(index(:notice_waits, [:due_at, :id], prefix: @prefix, where: "state = 'pending'"))

    create(
      index(:notice_waits, [:target_type, :target_ref, :scope_type, :scope_ref, :id],
        prefix: @prefix,
        name: :notice_waits_restore_index,
        where: "state = 'suspended'"
      )
    )
  end

  defp create_deliveries do
    create table(:notice_deliveries, prefix: @prefix) do
      add(:notice_id, reference(:notice_facts), null: false)
      add(:channel, :string, size: 12, null: false)
      add(:delivery_scope, :text, null: false)
      add(:state, :string, size: 16, null: false)
      add(:generation, :bigint, null: false, default: 1)
      add(:accepted_at, :timestamptz)
      add(:retain_until, :timestamptz)
      timestamps()
    end

    check(:notice_deliveries, :notice_deliveries_state_check, """
    channel = 'email' AND generation > 0
    AND octet_length(delivery_scope) <= 64 AND delivery_scope ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$' AND lower(delivery_scope) <> 'unknown'
    AND state IN ('pending', 'cancelled', 'accepted', 'unknown')
    AND ((state = 'accepted') = (accepted_at IS NOT NULL))
    """)

    create(
      unique_index(:notice_deliveries, [:notice_id, :channel, :delivery_scope], prefix: @prefix)
    )
  end

  defp create_read_receipts do
    create table(:read_receipts, prefix: @prefix) do
      add(:recipient_id, recipient(), null: false)
      add(:operation_ref, :uuid, null: false)
      add(:stream, :string, size: 16, null: false)
      add(:affected_count, :bigint, null: false)
      add(:completed_at, :timestamptz, null: false)
      timestamps()
    end

    check(:read_receipts, :read_receipts_state_check, """
    stream IN ('mention', 'notification') AND affected_count >= 0
    """)

    create(unique_index(:read_receipts, [:recipient_id, :operation_ref], prefix: @prefix))
  end

  defp recipient do
    references(:users, prefix: "accounts", type: :bigint, on_delete: :restrict)
  end

  defp reference(name, columns \\ []) do
    references(name, prefix: @prefix, type: :bigint, on_delete: :restrict, with: columns)
  end

  defp check(table_name, constraint_name, expression) do
    create(constraint(table_name, constraint_name, prefix: @prefix, check: expression))
  end
end
