defmodule GroupherServer.Repo.Migrations.CreateEmailReceipts do
  @moduledoc "将供应商受理凭据绑定到原尝试，同一账户回执不可重复分配。"
  use Ecto.Migration

  def up do
    create table(:email_receipts, prefix: "messaging", primary_key: false) do
      add(:attempt_id, references(:email_attempts, prefix: "messaging"), primary_key: true)
      add(:receipt_digest, :binary, null: false)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(unique_index(:email_receipts, [:receipt_digest], prefix: "messaging"))

    create(
      index(:email_attempts, [:account, :id], prefix: "messaging", where: "state = 'unknown'")
    )
  end

  def down do
    execute("LOCK TABLE messaging.email_receipts IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.email_receipts) THEN
        RAISE EXCEPTION 'email receipts exist';
      END IF;
    END $$;
    """)

    drop(index(:email_attempts, [:account, :id], prefix: "messaging"))
    drop(table(:email_receipts, prefix: "messaging"))
  end
end
