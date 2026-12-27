defmodule GroupherServer.Repo.Migrations.PreservePartialInboxReadReceipts do
  @moduledoc "保留不可续作的标读收据及已提交计数。"
  use Ecto.Migration

  @prefix "messaging"

  def up do
    alter table(:read_receipts, prefix: @prefix) do
      add(:interrupted, :boolean, default: false, null: false)
    end

    create(
      constraint(:read_receipts, :read_receipts_interrupted_check,
        prefix: @prefix,
        check: "NOT interrupted OR (completed_at IS NOT NULL AND affected_count > 0)"
      )
    )
  end

  def down do
    execute("LOCK TABLE messaging.read_receipts IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.read_receipts WHERE interrupted) THEN
        RAISE EXCEPTION 'partial inbox read receipts must be retained';
      END IF;
    END
    $$
    """)

    drop(constraint(:read_receipts, :read_receipts_interrupted_check, prefix: @prefix))

    alter table(:read_receipts, prefix: @prefix) do
      remove(:interrupted)
    end
  end
end
