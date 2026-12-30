defmodule GroupherServer.Repo.Migrations.CreateDocsCollections do
  use Ecto.Migration

  def up do
    create table(:docs_collections, prefix: "cms", primary_key: false) do
      add(:id, :uuid, primary_key: true)

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:title, :string, null: false)
      add(:slug, :string, null: false)
      add(:archived_at, :timestamptz)
      timestamps()
    end

    create(unique_index(:docs_collections, [:id, :community_id], prefix: "cms"))
    create(unique_index(:docs_collections, [:community_id, :slug], prefix: "cms"))

    create(
      constraint(:docs_collections, :docs_collection_slug,
        prefix: "cms",
        check: "length(slug) <= 64 AND slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'"
      )
    )

    create(
      constraint(:docs_collections, :docs_collection_title,
        prefix: "cms",
        check: "length(btrim(title)) BETWEEN 1 AND 120"
      )
    )

    create table(:docs_collection_settings, prefix: "cms", primary_key: false) do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(:default_collection_id, :uuid, null: false)
    end

    execute("""
    ALTER TABLE cms.docs_collection_settings ADD CONSTRAINT docs_default_collection_fk
      FOREIGN KEY (default_collection_id, community_id)
      REFERENCES cms.docs_collections (id, community_id)
    """)

    execute("""
    WITH defaults AS (
      INSERT INTO cms.docs_collections (id, community_id, title, slug, inserted_at, updated_at)
      SELECT gen_random_uuid(), id, 'Docs', 'docs', now(), now() FROM cms.communities
      RETURNING id, community_id
    )
    INSERT INTO cms.docs_collection_settings (community_id, default_collection_id)
      SELECT community_id, id FROM defaults
    """)
  end

  def down do
    drop(table(:docs_collection_settings, prefix: "cms"))
    drop(table(:docs_collections, prefix: "cms"))
  end
end
