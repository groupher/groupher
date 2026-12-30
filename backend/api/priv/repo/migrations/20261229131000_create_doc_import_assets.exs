defmodule GroupherServer.Repo.Migrations.CreateDocImportAssets do
  use Ecto.Migration

  @prefix "cms"

  def change do
    create table(:doc_import_assets, prefix: @prefix) do
      add(:job_id, references(:import_jobs, prefix: @prefix, with: [community_id: :community_id]),
        null: false
      )

      add(:community_id, :bigint, null: false)
      add(:actor_id, :bigint, null: false)
      add(:plan_revision, :integer, null: false)
      add(:target_key, :string, null: false)
      add(:content_key, :text, null: false)
      add(:asset_key, :text, null: false)
      add(:digest, :string, null: false)
      add(:object_key, :uuid, null: false)
      add(:public_ref, :string, null: false)
      add(:mime_type, :string, null: false)
      add(:size_bytes, :integer, null: false)
      add(:status, :string, null: false)
      add(:article_id, :uuid)
      add(:asset_id, references(:community_assets, prefix: @prefix))
      add(:expires_at, :timestamptz, null: false)
      timestamps()
    end

    create(
      unique_index(
        :doc_import_assets,
        [:job_id, :plan_revision, :target_key, :content_key, :asset_key],
        prefix: @prefix,
        name: :doc_import_assets_identity
      )
    )

    create(unique_index(:doc_import_assets, [:object_key], prefix: @prefix))
    create(unique_index(:doc_import_assets, [:public_ref], prefix: @prefix))
    create(unique_index(:doc_import_assets, [:asset_id], prefix: @prefix))
    create(index(:doc_import_assets, [:expires_at], prefix: @prefix, where: "status <> 'bound'"))

    create(
      constraint(:doc_import_assets, :doc_import_assets_state,
        prefix: @prefix,
        check: """
        (status = 'bound' AND article_id IS NOT NULL AND asset_id IS NOT NULL)
        OR (status IN ('uploading', 'staged', 'discarded') AND article_id IS NULL AND asset_id IS NULL)
        """
      )
    )

    create(
      constraint(:doc_import_assets, :doc_import_assets_metadata,
        prefix: @prefix,
        check: """
        plan_revision > 0 AND size_bytes BETWEEN 1 AND 10485760 AND mime_type = 'image/png'
        AND public_ref ~ '^asset_[a-zA-Z0-9_-]{1,74}$'
        AND digest ~ '^[0-9a-f]{64}$'
        """
      )
    )
  end
end
