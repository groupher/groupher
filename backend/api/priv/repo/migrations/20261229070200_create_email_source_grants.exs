defmodule GroupherServer.Repo.Migrations.CreateEmailSourceGrants do
  @moduledoc "原发生邮件授权，首次拒绝也保留，防止重放追认。"
  use Ecto.Migration

  def up do
    create table(:email_source_grants, prefix: "messaging", primary_key: false) do
      add(:recipient_id, references(:users, prefix: "accounts"), primary_key: true)
      add(:source_key, :binary, primary_key: true)
      add(:generation, :bigint)
      add(:inserted_at, :timestamptz, null: false)
    end
  end

  def down do
    execute("LOCK TABLE messaging.email_source_grants IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.email_source_grants) THEN
        RAISE EXCEPTION 'email source grants exist';
      END IF;
    END $$;
    """)

    drop(table(:email_source_grants, prefix: "messaging"))
  end
end
