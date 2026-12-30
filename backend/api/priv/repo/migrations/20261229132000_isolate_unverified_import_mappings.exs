defmodule GroupherServer.Repo.Migrations.IsolateUnverifiedImportMappings do
  use Ecto.Migration

  @prefix "cms"

  def up do
    execute(
      "LOCK TABLE cms.import_source_mappings, cms.import_connections IN SHARE ROW EXCLUSIVE MODE"
    )

    create table(:import_mapping_reviews, prefix: @prefix, primary_key: false) do
      add(
        :legacy_mapping_id,
        references(:import_source_mappings,
          prefix: @prefix,
          type: :bigint,
          on_delete: :delete_all
        ),
        primary_key: true
      )

      add(:community_id, :bigint, null: false)

      add(
        :collection_id,
        references(:docs_collections,
          type: :uuid,
          prefix: @prefix,
          with: [community_id: :community_id],
          on_delete: :delete_all
        ),
        null: false
      )

      add(:platform, :string, null: false)
      add(:source_ref, :text, null: false)
      add(:reason, :string, null: false)
      timestamps(updated_at: false)
    end

    create(
      index(:import_mapping_reviews, [:community_id, :collection_id, :platform, :source_ref],
        prefix: @prefix,
        name: :import_mapping_reviews_scope_index
      )
    )

    flush()

    # 仅登记待复核范围。历史外部路径和旧摘要不能证明 v2 的导航、正文身份或可恢复 Base。
    execute("""
    INSERT INTO cms.import_mapping_reviews
      (legacy_mapping_id, community_id, collection_id, platform, source_ref, reason, inserted_at)
    SELECT m.id, m.community_id, m.collection_id, c.platform,
      CASE WHEN c.platform = 'github' THEN lower(c.source_ref) ELSE c.source_ref END,
      'missing_verified_identity_and_base', now()
    FROM cms.import_source_mappings m
    JOIN cms.import_connections c ON c.id = m.connection_id AND c.community_id = m.community_id
    """)

    execute("""
    DO $$
    BEGIN
      IF (SELECT count(*) FROM cms.import_mapping_reviews) <>
         (SELECT count(*) FROM cms.import_source_mappings) THEN
        RAISE EXCEPTION '导入历史映射待复核数量不一致';
      END IF;
    END $$;
    """)
  end

  def down do
    raise "请按导入切换演练从备份恢复"
  end
end
