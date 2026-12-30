defmodule GroupherServer.Repo.Migrations.PersistImportPlansAndMappings do
  use Ecto.Migration

  @prefix "cms"

  def up do
    create table(:import_archives, prefix: @prefix) do
      add(:community_id, references(:communities, prefix: @prefix, on_delete: :delete_all),
        null: false
      )

      add(:actor_id, references(:users, prefix: "accounts", on_delete: :delete_all), null: false)
      add(:source_key, :string, null: false)
      add(:artifact_ref, :string, null: false)
      add(:digest, :string, null: false)
      add(:expires_at, :timestamptz, null: false)
      timestamps()
    end

    create(unique_index(:import_archives, [:artifact_ref], prefix: @prefix))

    create table(:import_datasets, prefix: @prefix) do
      add(:job_id, references(:import_jobs, prefix: @prefix, on_delete: :delete_all), null: false)
      add(:manifest, :text, null: false)
      add(:blockers, {:array, :map}, null: false, default: [])
      timestamps()
    end

    create(unique_index(:import_datasets, [:job_id], prefix: @prefix))

    create table(:import_plans, prefix: @prefix) do
      add(:job_id, references(:import_jobs, prefix: @prefix, on_delete: :delete_all), null: false)
      add(:plan_revision, :integer, null: false)
      add(:payload, :text, null: false)
      add(:digest, :string, null: false)
      timestamps()
    end

    create(unique_index(:import_plans, [:job_id, :plan_revision], prefix: @prefix))

    alter table(:import_job_targets, prefix: @prefix) do
      add(:source_collection_keys, {:array, :string}, null: false, default: [])
    end

    create_mappings()
  end

  defp create_mappings do
    create table(:import_collection_mappings, prefix: @prefix) do
      add(:community_id, :bigint, null: false)

      add(
        :connection_id,
        references(:import_connections,
          prefix: @prefix,
          with: [community_id: :community_id]
        ),
        null: false
      )

      add(
        :collection_id,
        references(:docs_collections,
          prefix: @prefix,
          type: :uuid,
          with: [community_id: :community_id]
        ),
        null: false
      )

      add(:source_collection_key, :string, null: false)
      timestamps()
    end

    create(
      unique_index(
        :import_collection_mappings,
        [:community_id, :connection_id, :source_collection_key, :collection_id],
        prefix: @prefix,
        name: :import_collection_mapping_identity
      )
    )

    create table(:import_navigation_mappings, prefix: @prefix) do
      add(
        :collection_mapping_id,
        references(:import_collection_mappings,
          prefix: @prefix,
          on_delete: :delete_all
        ),
        null: false
      )

      add(:node_key, :string, null: false)
      add(:node_type, :string, null: false)
      add(:content_key, :string)
      add(:tree_node_id, :string, null: false)
      add(:navigation_digest, :string, null: false)
      timestamps()
    end

    create(
      unique_index(:import_navigation_mappings, [:collection_mapping_id, :node_key],
        prefix: @prefix
      )
    )

    create table(:import_content_mappings, prefix: @prefix) do
      add(:community_id, :bigint, null: false)

      add(
        :connection_id,
        references(:import_connections,
          prefix: @prefix,
          with: [community_id: :community_id]
        ),
        null: false
      )

      add(
        :collection_id,
        references(:docs_collections,
          prefix: @prefix,
          type: :uuid,
          with: [community_id: :community_id]
        ),
        null: false
      )

      add(:content_key, :string, null: false)
      add(:article_id, :uuid, null: false)
      add(:baseline, :map, null: false)
      add(:revision, :integer, null: false, default: 1)
      timestamps()
    end

    create(
      unique_index(
        :import_content_mappings,
        [:community_id, :collection_id, :connection_id, :content_key],
        prefix: @prefix,
        name: :import_content_mapping_identity
      )
    )

    create table(:import_retained_decisions, prefix: @prefix) do
      add(
        :content_mapping_id,
        references(:import_content_mappings,
          prefix: @prefix,
          on_delete: :delete_all
        ),
        null: false
      )

      add(:fingerprint, :map, null: false)
      timestamps()
    end

    create(unique_index(:import_retained_decisions, [:content_mapping_id], prefix: @prefix))
  end

  def down do
    raise "请按导入切换演练从备份恢复"
  end
end
