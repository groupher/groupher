defmodule GroupherServer.Repo.Migrations.CreateBindingInstances do
  use Ecto.Migration

  def up do
    create table(:binding_instances, prefix: "cms", primary_key: false) do
      add(:id, :bigint, primary_key: true, generated: "ALWAYS AS IDENTITY (NO CYCLE)")
      add(:article_id, :uuid, null: false)
      add(:community_id, :bigint, null: false)
      add(:community_ref, :text, null: false)
      add(:physical_binding_id, :bigint, null: false)
      add(:opened_at, :timestamptz, null: false)
      add(:open_operation_ref, :uuid, null: false)
      add(:closed_at, :timestamptz)
      add(:close_operation_ref, :uuid)
      add(:close_reason, :text)
    end

    create(
      constraint(:binding_instances, :binding_instances_identity_check,
        prefix: "cms",
        check:
          "id > 0 AND community_id > 0 AND physical_binding_id > 0 AND btrim(community_ref) <> ''"
      )
    )

    create(
      constraint(:binding_instances, :binding_instances_closure_check,
        prefix: "cms",
        check: """
        (closed_at IS NULL AND close_operation_ref IS NULL AND close_reason IS NULL)
        OR (closed_at IS NOT NULL AND closed_at >= opened_at AND close_operation_ref IS NOT NULL
            AND close_reason IS NOT NULL AND close_reason IN ('move', 'merge', 'unbind', 'purge'))
        """
      )
    )

    create(
      unique_index(:binding_instances, [:physical_binding_id],
        prefix: "cms",
        name: :binding_instances_active_physical_index,
        where: "closed_at IS NULL"
      )
    )

    create(
      unique_index(:binding_instances, [:article_id, :community_id],
        prefix: "cms",
        name: :binding_instances_active_scope_index,
        where: "closed_at IS NULL"
      )
    )

    create(
      unique_index(:binding_instances, [:physical_binding_id, :open_operation_ref],
        prefix: "cms",
        name: :binding_instances_open_operation_index
      )
    )

    create(
      unique_index(:binding_instances, [:article_id, :community_id, :open_operation_ref],
        prefix: "cms",
        name: :binding_instances_scope_operation_index
      )
    )

    create(index(:binding_instances, [:article_id, :physical_binding_id, :id], prefix: "cms"))
  end

  def down do
    execute("""
    LOCK TABLE cms.binding_instances IN ACCESS EXCLUSIVE MODE
    """)

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.binding_instances)
         OR (SELECT is_called FROM cms.binding_instances_id_seq) THEN
        RAISE EXCEPTION 'binding instance identities have been allocated';
      END IF;
    END
    $$;
    """)

    drop(table(:binding_instances, prefix: "cms"))
  end
end
