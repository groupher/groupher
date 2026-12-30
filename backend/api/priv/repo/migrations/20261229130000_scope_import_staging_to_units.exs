defmodule GroupherServer.Repo.Migrations.ScopeImportStagingToUnits do
  use Ecto.Migration

  @prefix "cms"

  def up do
    drop(
      index(:import_job_items, [:job_id, :external_ref],
        prefix: @prefix,
        name: :import_job_items_job_source_index
      )
    )

    drop(
      index(:import_job_bodies, [:job_id, :external_ref],
        prefix: @prefix,
        name: :import_job_bodies_job_source_index
      )
    )

    rename(table(:import_job_items, prefix: @prefix), :external_ref, to: :content_key)

    alter table(:import_job_items, prefix: @prefix) do
      add(:plan_revision, :integer)
      add(:unit_id, :uuid)
      add(:source_digest, :string)
      add(:result_digest, :string)
      modify(:target_ref, :uuid, null: true)
      modify(:title, :string, null: true)
      modify(:slug, :string, null: true)
      modify(:route, :text, null: true)
      modify(:source_revision, :string, null: true)
      modify(:source_version, :string, null: true)
      modify(:source_hash, :string, null: true)
    end

    alter table(:import_job_bodies, prefix: @prefix) do
      modify(:external_ref, :text, null: true)
    end

    create(
      unique_index(:import_job_items, [:job_id, :plan_revision, :unit_id, :content_key],
        prefix: @prefix,
        name: :import_job_items_unit_content_index
      )
    )

    create(
      constraint(:import_job_items, :import_job_items_unit_identity,
        prefix: @prefix,
        check:
          "(plan_revision IS NULL AND unit_id IS NULL AND source_digest IS NULL AND source_hash IS NOT NULL) OR (plan_revision > 0 AND plan_revision IS NOT NULL AND unit_id IS NOT NULL AND source_digest IS NOT NULL)"
      )
    )

    drop(index(:import_job_attempts, [:job_id, :command_id], prefix: @prefix))

    create(
      unique_index(:import_job_attempts, [:job_id, :command_id],
        prefix: @prefix,
        where: "phase = 'analyze'"
      )
    )

    create(
      unique_index(:import_job_attempts, [:job_id, :plan_revision, :unit_id, :command_id],
        prefix: @prefix,
        where: "phase = 'apply'"
      )
    )
  end

  def down do
    raise "请按导入切换演练从备份恢复"
  end
end
