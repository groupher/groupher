defmodule GroupherServer.Repo.Migrations.CreateEmailAttempts do
  @moduledoc "MSG5.a 隔离投递排期、冻结归属和对账凭据。"
  use Ecto.Migration

  @prefix "messaging"

  def up do
    create table(:email_attempts, prefix: @prefix) do
      add(:account, :string, size: 128, null: false)
      add(:request_key, :string, size: 32, null: false)
      add(:generation, :bigint, null: false)
      add(:owner, :string, size: 128, null: false)
      add(:request_ref, :string, size: 128, null: false)
      add(:message, :map, null: false)
      add(:item_count, :integer, null: false)
      add(:state, :string, null: false, default: "unknown")
      add(:started, :boolean, null: false, default: false)
      add(:outcome, :string)
      add(:retry_after_seconds, :bigint)
      timestamps()
    end

    create(unique_index(:email_attempts, [:account, :request_key], prefix: @prefix))

    check(:email_attempts, """
    request_key ~ '^[0-9a-f]{32}$' AND generation > 0 AND item_count BETWEEN 1 AND 100
    AND account ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$'
    AND owner ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$'
    AND request_ref ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$'
    AND state IN ('unknown','confirmed','released')
    AND (outcome IS NULL OR outcome IN ('accepted','key_permanently_closed','rate_limited',
      'response_lost','credentials_expired','permanent_rejection','unclassified'))
    AND (state = 'confirmed') = (outcome IS NOT DISTINCT FROM 'accepted')
    AND (state = 'released') = (outcome IS NOT DISTINCT FROM 'key_permanently_closed')
    AND (outcome IS NOT DISTINCT FROM 'rate_limited') = (retry_after_seconds IS NOT NULL)
    AND retry_after_seconds >= 0
    """)

    create table(:email_deliveries, prefix: @prefix, primary_key: false) do
      add(:delivery_id, reference(:notice_deliveries), primary_key: true)
      add(:address_revision, :bigint, null: false)
      add(:disclosure, :string, null: false)
      add(:slot, :map)
      add(:due_at, :timestamptz)
      add(:eligibility, :string, null: false)
      add(:owner, :string, size: 128)
      add(:attempt_id, reference(:email_attempts))
      timestamps()
    end

    create(
      index(:email_deliveries, [:due_at, :delivery_id],
        prefix: @prefix,
        where: "attempt_id IS NULL AND owner IS NULL AND due_at IS NOT NULL"
      )
    )

    check(:email_deliveries, """
    address_revision > 0 AND disclosure IN ('public','private')
    AND eligibility IN ('planned','invalid','deferred')
    AND (slot IS NULL) = (due_at IS NULL)
    AND (owner IS NULL OR (due_at IS NOT NULL AND owner ~ '^[A-Za-z0-9][A-Za-z0-9_-]*$'))
    AND (attempt_id IS NULL OR owner IS NOT NULL)
    """)

    create table(:email_attempt_items, prefix: @prefix, primary_key: false) do
      add(:attempt_id, reference(:email_attempts), primary_key: true)
      add(:delivery_id, reference(:email_deliveries, column: :delivery_id), primary_key: true)
      add(:revision, :bigint, null: false)
      add(:continuity, :bigint, null: false)
      add(:reason, :string, null: false)
    end

    create(index(:email_attempt_items, [:delivery_id], prefix: @prefix))

    check(:email_attempt_items, """
    revision > 0 AND continuity > 0 AND reason IN ('mention','interaction','subscription')
    """)
  end

  def down do
    tables = ~w(notice_deliveries email_deliveries email_attempts email_attempt_items)

    for table <- tables do
      execute("LOCK TABLE messaging.#{table} IN ACCESS EXCLUSIVE MODE")
    end

    for table <- tables do
      execute("""
      DO $$
      BEGIN
        IF EXISTS (SELECT 1 FROM messaging.#{table}) THEN
          RAISE EXCEPTION 'delivery evidence is not empty: #{table}';
        END IF;
      END $$;
      """)
    end

    for table <- ~w(email_attempt_items email_deliveries email_attempts)a do
      drop(table(table, prefix: @prefix))
    end
  end

  defp reference(table, opts \\ []) do
    references(table, [prefix: @prefix, on_delete: :restrict] ++ opts)
  end

  defp check(table, rule) do
    create(constraint(table, :"#{table}_state_check", prefix: @prefix, check: rule))
  end
end
