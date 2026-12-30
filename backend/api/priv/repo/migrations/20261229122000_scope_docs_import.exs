defmodule GroupherServer.Repo.Migrations.ScopeDocsImport do
  use Ecto.Migration

  # 两张表已有 thread = 'doc' 约束。切换前每个社区仅有一套 Docs。
  def up do
    execute("LOCK TABLE cms.import_jobs IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM cms.import_jobs WHERE status IN ('staging', 'ready', 'applying')
      ) THEN
        RAISE EXCEPTION 'Docs 导入任务尚未排空，请先排空 staging、ready、applying 任务再执行迁移';
      END IF;
    END
    $$;
    """)

    execute("""
    ALTER TABLE cms.import_jobs ADD COLUMN collection_id uuid
    """)

    execute("""
    ALTER TABLE cms.import_source_mappings
      ADD COLUMN community_id bigint, ADD COLUMN collection_id uuid
    """)

    execute("""
    UPDATE cms.import_jobs j SET collection_id = s.default_collection_id
    FROM cms.docs_collection_settings s WHERE s.community_id = j.community_id
    """)

    execute("""
    UPDATE cms.import_source_mappings m
    SET community_id = c.community_id, collection_id = s.default_collection_id
    FROM cms.import_connections c
    JOIN cms.docs_collection_settings s ON s.community_id = c.community_id
    WHERE c.id = m.connection_id
    """)

    execute("""
    ALTER TABLE cms.import_jobs
      ALTER COLUMN collection_id SET NOT NULL,
      ADD CONSTRAINT import_jobs_collection_fk FOREIGN KEY (collection_id, community_id)
        REFERENCES cms.docs_collections (id, community_id)
    """)

    execute("""
    ALTER TABLE cms.import_connections
      ADD CONSTRAINT import_connections_community_key UNIQUE (id, community_id)
    """)

    execute("""
    ALTER TABLE cms.import_jobs
      ADD CONSTRAINT import_jobs_connection_fk FOREIGN KEY (connection_id, community_id)
        REFERENCES cms.import_connections (id, community_id) ON DELETE CASCADE
    """)

    execute("""
    ALTER TABLE cms.import_source_mappings
      ALTER COLUMN community_id SET NOT NULL,
      ALTER COLUMN collection_id SET NOT NULL,
      ADD CONSTRAINT import_source_mappings_connection_fk FOREIGN KEY (connection_id, community_id)
        REFERENCES cms.import_connections (id, community_id) ON DELETE CASCADE,
      ADD CONSTRAINT import_source_mappings_collection_fk FOREIGN KEY (collection_id, community_id)
        REFERENCES cms.docs_collections (id, community_id)
    """)

    execute("""
    DROP INDEX cms.import_jobs_preview_index
    """)

    execute("""
    CREATE UNIQUE INDEX import_jobs_preview_index
      ON cms.import_jobs (community_id, collection_id, preview_ref)
    """)

    execute("""
    DROP INDEX cms.import_source_mappings_source_index
    """)

    execute("""
    CREATE UNIQUE INDEX import_source_mappings_source_index
      ON cms.import_source_mappings (connection_id, collection_id, thread, external_ref)
    """)
  end

  def down do
    execute("""
    DROP INDEX cms.import_jobs_preview_index
    """)

    execute("""
    CREATE UNIQUE INDEX import_jobs_preview_index ON cms.import_jobs (community_id, preview_ref)
    """)

    execute("""
    DROP INDEX cms.import_source_mappings_source_index
    """)

    execute("""
    CREATE UNIQUE INDEX import_source_mappings_source_index
      ON cms.import_source_mappings (connection_id, thread, external_ref)
    """)

    execute("""
    ALTER TABLE cms.import_source_mappings DROP COLUMN collection_id, DROP COLUMN community_id
    """)

    execute("""
    ALTER TABLE cms.import_jobs DROP CONSTRAINT import_jobs_connection_fk
    """)

    execute("""
    ALTER TABLE cms.import_connections DROP CONSTRAINT import_connections_community_key
    """)

    execute("""
    ALTER TABLE cms.import_jobs DROP COLUMN collection_id
    """)
  end
end
