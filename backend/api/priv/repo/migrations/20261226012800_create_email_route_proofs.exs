defmodule GroupherServer.Repo.Migrations.CreateEmailRouteProofs do
  @moduledoc "MSG5.a 隔离地址证明和冻结资格。账号地址变化只使已有证明失效。"
  use Ecto.Migration

  @prefix "messaging"

  def up do
    create table(:email_route_proofs, prefix: @prefix, primary_key: false) do
      add(:recipient_id, references(:users, prefix: "accounts", on_delete: :restrict),
        primary_key: true
      )

      add(:address_fingerprint, :binary, null: false)
      add(:address_revision, :bigint, null: false)
      add(:channel_generation, :bigint, null: false)
      add(:verified_at, :timestamptz)
      add(:enabled, :boolean, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:intent_fingerprint, :binary, null: false)
      add(:updated_at, :timestamptz, null: false)
    end

    create(
      constraint(:email_route_proofs, :email_route_proofs_valid,
        prefix: @prefix,
        check: """
        recipient_id > 0 AND address_revision > 0 AND channel_generation > 0
        AND octet_length(address_fingerprint) = 32 AND octet_length(intent_fingerprint) = 32
        """
      )
    )

    create table(:email_attempt_authority, prefix: @prefix, primary_key: false) do
      add(:delivery_id, :bigint, primary_key: true)

      add(
        :attempt_id,
        references(:email_attempt_items,
          column: :attempt_id,
          with: [delivery_id: :delivery_id],
          prefix: @prefix,
          on_delete: :restrict
        ),
        primary_key: true
      )

      add(:address_revision, :bigint, null: false)
      add(:channel_generation, :bigint, null: false)
      add(:proof_fingerprint, :binary, null: false)
    end

    create(
      constraint(:email_attempt_authority, :email_attempt_authority_valid,
        prefix: @prefix,
        check: """
        address_revision > 0 AND channel_generation > 0 AND octet_length(proof_fingerprint) = 32
        """
      )
    )

    execute("""
    CREATE FUNCTION messaging.invalidate_email_route_proof() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      UPDATE messaging.email_route_proofs
      SET address_revision = address_revision + 1, verified_at = NULL, updated_at = CURRENT_TIMESTAMP
      WHERE recipient_id = NEW.id;
      RETURN NEW;
    END;
    $$;
    """)

    execute("""
    CREATE TRIGGER invalidate_email_route_proof
    AFTER UPDATE OF email ON accounts.users
    FOR EACH ROW WHEN (OLD.email IS DISTINCT FROM NEW.email)
    EXECUTE FUNCTION messaging.invalidate_email_route_proof();
    """)
  end

  def down do
    execute("LOCK TABLE accounts.users IN ACCESS EXCLUSIVE MODE")

    execute(
      "LOCK TABLE messaging.email_route_proofs, messaging.email_attempt_authority IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM messaging.email_route_proofs)
         OR EXISTS (SELECT 1 FROM messaging.email_attempt_authority) THEN
        RAISE EXCEPTION 'email route evidence is not empty';
      END IF;
    END $$;
    """)

    execute("DROP TRIGGER invalidate_email_route_proof ON accounts.users")
    execute("DROP FUNCTION messaging.invalidate_email_route_proof()")
    drop(table(:email_attempt_authority, prefix: @prefix))
    drop(table(:email_route_proofs, prefix: @prefix))
  end
end
