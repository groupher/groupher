defmodule GroupherServer.Repo.Migrations.RecordImportMappingDetachments do
  use Ecto.Migration

  @prefix "cms"

  def up do
    create table(:import_mapping_detachments, prefix: @prefix, primary_key: false) do
      add(
        :legacy_mapping_id,
        references(:import_mapping_reviews,
          type: :bigint,
          column: :legacy_mapping_id,
          prefix: @prefix
        ),
        primary_key: true
      )

      add(:community_id, :bigint, null: false)
      add(:collection_id, :uuid, null: false)
      add(:actor_id, :bigint, null: false)
      add(:command_id, :uuid, null: false)
      add(:evidence_digest, :string, null: false)
      add(:evidence, :map, null: false)
      add(:reason, :text, null: false)
      timestamps(updated_at: false)
    end

    create(
      unique_index(:import_mapping_detachments, [:community_id, :actor_id, :command_id],
        prefix: @prefix,
        name: :import_mapping_detachments_command_index
      )
    )

    create(
      constraint(:import_mapping_detachments, :import_mapping_detachments_evidence,
        prefix: @prefix,
        check: "evidence_digest ~ '^[a-f0-9]{64}$' AND length(btrim(reason)) BETWEEN 1 AND 500"
      )
    )
  end

  def down do
    raise "请按导入切换演练从备份恢复"
  end
end
