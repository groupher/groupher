defmodule GroupherServer.Repo.Migrations.CreateEmailChallenges do
  @moduledoc "一次性邮箱验证挑战，绑定地址证明版本。"
  use Ecto.Migration

  def up do
    create table(:email_challenges, prefix: "messaging", primary_key: false) do
      add(
        :recipient_id,
        references(:email_route_proofs, prefix: "messaging", column: :recipient_id),
        primary_key: true
      )

      add(:revision, :bigint, null: false)
      add(:token_digest, :binary, null: false)
      add(:expires_at, :timestamptz, null: false)
    end
  end

  def down do
    execute("LOCK TABLE messaging.email_challenges IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.email_challenges) THEN
        RAISE EXCEPTION 'email verification challenges exist';
      END IF;
    END $$;
    """)

    drop(table(:email_challenges, prefix: "messaging"))
  end
end
