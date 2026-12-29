defmodule GroupherServer.Repo.Migrations.CreateBindingMatchFacts do
  use Ecto.Migration

  @prefix "cms"

  def up do
    create table(:binding_match_facts, prefix: @prefix, primary_key: false) do
      add(
        :instance_id,
        references(:binding_instances, prefix: @prefix, type: :bigint, on_delete: :restrict),
        primary_key: true
      )

      add(:revision, :bigint, primary_key: true)
      add(:operation_ref, :uuid, null: false)
      add(:operation_index, :integer, null: false)
      add(:type, :text, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:snapshot_id, :uuid)
      add(:tags, :jsonb, null: false)
    end

    create(
      unique_index(:binding_match_facts, [:instance_id, :operation_ref, :operation_index],
        prefix: @prefix
      )
    )

    create(
      constraint(:binding_match_facts, :binding_match_facts_identity,
        prefix: @prefix,
        check: """
        revision > 0 AND operation_index >= 0
        AND type IN ('baseline','tags','publish','closed')
        AND (type = 'baseline') = (revision = 1)
        AND (type <> 'publish' OR snapshot_id IS NOT NULL)
        AND jsonb_typeof(tags) = 'array'
        """
      )
    )
  end

  def down do
    execute("LOCK TABLE cms.binding_match_facts IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.binding_match_facts) THEN
        RAISE EXCEPTION 'binding match evidence exists';
      END IF;
    END
    $$
    """)

    drop(table(:binding_match_facts, prefix: @prefix))
  end
end
