defmodule GroupherServer.Repo.Migrations.CreatePostPublications do
  use Ecto.Migration

  def up do
    create table(:post_publications, prefix: "cms", primary_key: false) do
      add(:occurrence_ref, :uuid, primary_key: true)
      add(:target_ref, :uuid, null: false)
      add(:scope_ref, references(:binding_instances, type: :bigint, prefix: "cms"), null: false)
      add(:physical_binding_id, :bigint, null: false)
      add(:community_id, :bigint, null: false)
      add(:community_ref, :text, null: false)
      add(:author_id, :bigint, null: false)
      add(:selection_ref, :uuid, null: false)
      add(:selection_operation_ref, :uuid, null: false)
      add(:published_at, :timestamptz, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:operation_ref, :uuid, null: false)
      add(:suboperation_ref, :text, null: false)
      add(:article_lifecycle_version, :bigint, null: false)
      add(:community_lifecycle_version, :bigint, null: false)
      add(:rule_boundary, :bigint)
      add(:post_generation, :bigint)
      add(:post_enabled_from_boundary, :bigint)
    end

    create(unique_index(:post_publications, [:scope_ref], prefix: "cms"))
    create(unique_index(:post_publications, [:operation_ref, :suboperation_ref], prefix: "cms"))

    create(
      constraint(:post_publications, :post_publications_identity,
        prefix: "cms",
        check: """
        physical_binding_id > 0 AND community_id > 0 AND author_id > 0
        AND btrim(community_ref) <> '' AND suboperation_ref = scope_ref::text
        AND article_lifecycle_version > 0 AND community_lifecycle_version > 0
        AND occurred_at >= published_at AND occurred_at = date_trunc('second', occurred_at)
        """
      )
    )

    create(
      constraint(:post_publications, :post_publications_rule_proof,
        prefix: "cms",
        check: """
        (rule_boundary IS NULL AND post_generation IS NULL AND post_enabled_from_boundary IS NULL)
        OR (rule_boundary IS NOT NULL AND rule_boundary >= 0 AND post_generation IS NOT NULL
            AND post_generation > 0 AND (post_enabled_from_boundary IS NULL
                OR post_enabled_from_boundary BETWEEN 0 AND rule_boundary))
        """
      )
    )
  end

  def down do
    execute("LOCK TABLE cms.post_publications IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.post_publications) THEN
        RAISE EXCEPTION 'post publication evidence exists';
      END IF;
    END
    $$
    """)

    drop(table(:post_publications, prefix: "cms"))
  end
end
