defmodule GroupherServer.Repo.Migrations.CreateMembershipProofs do
  use Ecto.Migration

  @prefix "cms"

  def up do
    create table(:membership_proof_domains, prefix: @prefix, primary_key: false) do
      add(:community_id, :bigint, primary_key: true)
      add(:community_ref, :text, null: false)
      add(:boundary, :bigint, null: false, default: 0)
      add(:opened_by_id, :bigint, null: false)
      add(:authority_id, :bigint, null: false)
      add(:authority_revision, :bigint, null: false)
    end

    create(unique_index(:membership_proof_domains, [:community_ref], prefix: @prefix))

    create(
      constraint(:membership_proof_domains, :membership_proof_domain_valid,
        prefix: @prefix,
        check: """
        community_id > 0 AND btrim(community_ref) <> '' AND boundary >= 0
        AND opened_by_id > 0 AND authority_id > 0 AND authority_revision > 0
        """
      )
    )

    create table(:membership_proof_entries, prefix: @prefix, primary_key: false) do
      add(:id, :bigserial, primary_key: true)

      add(
        :community_id,
        references(:membership_proof_domains,
          type: :bigint,
          column: :community_id,
          prefix: @prefix
        ),
        null: false
      )

      add(:boundary, :bigint, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:step_ref, :uuid, null: false)
      add(:actor_id, :bigint, null: false)
      add(:authority_id, :bigint, null: false)
      add(:authority_revision, :bigint, null: false)
      add(:action, :text, null: false)
      add(:user_id, :bigint)
      add(:membership_id, :bigint)
      add(:grant_boundary, :bigint)
      add(:occurrence_ref, :uuid)
    end

    create(unique_index(:membership_proof_entries, [:community_id, :boundary], prefix: @prefix))

    create(
      unique_index(:membership_proof_entries, [:community_id, :operation_ref, :step_ref],
        prefix: @prefix,
        name: :membership_proof_operation
      )
    )

    create(
      unique_index(:membership_proof_entries, [:community_id, :occurrence_ref],
        prefix: @prefix,
        where: "occurrence_ref IS NOT NULL",
        name: :membership_proof_occurrence
      )
    )

    create(
      unique_index(:membership_proof_entries, [:membership_id],
        prefix: @prefix,
        where: "membership_id IS NOT NULL"
      )
    )

    create(
      index(:membership_proof_entries, [:community_id, :user_id, :boundary],
        prefix: @prefix,
        where: "action = 'grant'",
        name: :membership_proof_grants
      )
    )

    create(
      unique_index(:membership_proof_entries, [:community_id, :user_id, :id, :boundary],
        prefix: @prefix,
        name: :membership_proof_identity
      )
    )

    create(
      constraint(:membership_proof_entries, :membership_proof_entry_valid,
        prefix: @prefix,
        check: """
        id > 0 AND boundary > 0 AND actor_id > 0 AND authority_id > 0 AND authority_revision > 0
        AND (
          (action = 'grant' AND user_id IS NOT NULL AND user_id > 0
            AND occurrence_ref IS NULL AND membership_id IS NULL AND grant_boundary IS NULL)
          OR (action = 'revoke' AND user_id IS NOT NULL AND user_id > 0
            AND occurrence_ref IS NULL AND membership_id IS NOT NULL AND membership_id > 0
            AND grant_boundary IS NOT NULL AND grant_boundary > 0 AND grant_boundary < boundary)
          OR (action = 'occurrence' AND occurrence_ref IS NOT NULL AND user_id IS NULL
            AND membership_id IS NULL AND grant_boundary IS NULL)
        )
        """
      )
    )

    execute("""
    ALTER TABLE cms.membership_proof_entries ADD CONSTRAINT membership_proof_start
    FOREIGN KEY (community_id, user_id, membership_id, grant_boundary)
    REFERENCES cms.membership_proof_entries (community_id, user_id, id, boundary)
    """)
  end

  def down do
    execute(
      "LOCK TABLE cms.membership_proof_domains, cms.membership_proof_entries IN ACCESS EXCLUSIVE MODE"
    )

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.membership_proof_domains)
        OR EXISTS (SELECT 1 FROM cms.membership_proof_entries) THEN
        RAISE EXCEPTION 'membership proof evidence exists';
      END IF;
    END
    $$
    """)

    drop(table(:membership_proof_entries, prefix: @prefix))
    drop(table(:membership_proof_domains, prefix: @prefix))
  end
end
