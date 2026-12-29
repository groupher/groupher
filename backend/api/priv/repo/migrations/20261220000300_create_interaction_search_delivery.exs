defmodule GroupherServer.Repo.Migrations.CreateInteractionSearchDelivery do
  use Ecto.Migration

  def change do
    create table(:search_document_keys, prefix: "cms") do
      add(:provider, :text, null: false)
      add(:index_name, :text, null: false)
      add(:document_key, :text, null: false)
      add(:resource_identity, :uuid, null: false)
      add(:latest_document_revision, :bigint, null: false)
      add(:confirmed_revision, :bigint, null: false, default: 0)
      add(:deleted, :boolean, null: false, default: false)
      timestamps()
    end

    create(
      unique_index(:search_document_keys, [:provider, :index_name, :document_key],
        prefix: "cms",
        name: :search_document_keys_provider_key_index
      )
    )

    create(index(:search_document_keys, [:resource_identity], prefix: "cms"))

    create(
      constraint(:search_document_keys, :search_document_revision_check,
        prefix: "cms",
        check:
          "latest_document_revision > 0 AND confirmed_revision >= 0 AND confirmed_revision <= latest_document_revision"
      )
    )

    create table(:search_deletion_deliveries, prefix: "cms") do
      add(:deletion_id, :uuid, null: false)
      add(:provider, :text, null: false)
      add(:index_name, :text, null: false)
      add(:document_key, :text, null: false)
      add(:resource_identity, :uuid, null: false)
      add(:delete_revision, :bigint, null: false)
      add(:state, :text, null: false, default: "pending")
      add(:attempts, :integer, null: false, default: 0)
      add(:lease_token, :uuid)
      add(:last_error, :text)
      timestamps()
    end

    create(
      unique_index(
        :search_deletion_deliveries,
        [:deletion_id, :provider, :index_name, :document_key],
        prefix: "cms",
        name: :search_deletion_intent_key_index
      )
    )

    create(index(:search_deletion_deliveries, [:state, :id], prefix: "cms"))

    create(
      constraint(:search_deletion_deliveries, :search_delete_delivery_state_check,
        prefix: "cms",
        check:
          "delete_revision > 0 AND attempts >= 0 AND state IN ('pending', 'claimed', 'confirmed', 'failed')"
      )
    )
  end
end
