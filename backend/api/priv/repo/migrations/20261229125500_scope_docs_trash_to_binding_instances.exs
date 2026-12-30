defmodule GroupherServer.Repo.Migrations.ScopeDocsTrashToBindingInstances do
  use Ecto.Migration

  @prefix "cms"

  def up do
    alter table(:trashed_doc_articles, prefix: @prefix) do
      add(:binding_instance_id, :bigint)
    end

    # 切换前 Doc 只能保留同一段连续绑定。缺少原绑定或实例时拒绝迁移。
    execute("""
    UPDATE cms.trashed_doc_articles AS t
    SET binding_instance_id = i.id
    FROM cms.binding_instances AS i
    JOIN cms.article_bindings AS b
      ON b.id = i.physical_binding_id AND b.article_id = i.article_id
      AND b.community_id = i.community_id AND b.thread = 'doc'
    WHERE i.community_id = t.community_id AND i.article_id = t.article_id
      AND i.closed_at IS NULL
    """)

    alter table(:trashed_doc_articles, prefix: @prefix) do
      modify(:binding_instance_id, :bigint, null: false)
    end

    create(unique_index(:binding_instances, [:id, :community_id, :article_id], prefix: @prefix))

    execute("""
    ALTER TABLE cms.trashed_doc_articles
      ADD CONSTRAINT docs_trash_binding_instance_fkey
      FOREIGN KEY (binding_instance_id, community_id, article_id)
      REFERENCES cms.binding_instances (id, community_id, article_id)
      ON DELETE RESTRICT
    """)

    drop(unique_index(:trashed_doc_articles, [:collection_id, :article_id], prefix: @prefix))

    create(
      unique_index(:trashed_doc_articles, [:collection_id, :binding_instance_id], prefix: @prefix)
    )

    # 写入时在数据库中冻结当前物理绑定对应的实例，禁止后续改挂。
    execute("""
    CREATE FUNCTION cms.bind_docs_trash_instance() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE active_id bigint;
    BEGIN
      IF TG_OP = 'UPDATE' THEN
        IF NEW.binding_instance_id IS DISTINCT FROM OLD.binding_instance_id THEN
          RAISE EXCEPTION 'Doc trash binding instance is immutable' USING ERRCODE = '23514';
        END IF;
        RETURN NEW;
      END IF;

      SELECT i.id INTO STRICT active_id
      FROM cms.binding_instances AS i
      JOIN cms.article_bindings AS b
        ON b.id = i.physical_binding_id AND b.article_id = i.article_id
        AND b.community_id = i.community_id AND b.thread = 'doc'
      WHERE i.community_id = NEW.community_id AND i.article_id = NEW.article_id
        AND i.closed_at IS NULL
      FOR SHARE OF i;

      IF NEW.binding_instance_id IS NOT NULL AND NEW.binding_instance_id <> active_id THEN
        RAISE EXCEPTION 'Doc trash binding instance mismatch' USING ERRCODE = '23514';
      END IF;
      NEW.binding_instance_id := active_id;
      RETURN NEW;
    END $$;
    """)

    execute("""
    CREATE TRIGGER bind_docs_trash_instance
    BEFORE INSERT OR UPDATE OF binding_instance_id ON cms.trashed_doc_articles
    FOR EACH ROW EXECUTE FUNCTION cms.bind_docs_trash_instance()
    """)
  end

  def down do
    # 同集合已经保留两段历史时，恢复旧唯一索引会失败并回滚整个迁移。
    create(unique_index(:trashed_doc_articles, [:collection_id, :article_id], prefix: @prefix))
    execute("DROP TRIGGER bind_docs_trash_instance ON cms.trashed_doc_articles")
    execute("DROP FUNCTION cms.bind_docs_trash_instance()")
    drop(constraint(:trashed_doc_articles, :docs_trash_binding_instance_fkey, prefix: @prefix))

    drop(
      unique_index(:trashed_doc_articles, [:collection_id, :binding_instance_id], prefix: @prefix)
    )

    drop(unique_index(:binding_instances, [:id, :community_id, :article_id], prefix: @prefix))

    alter table(:trashed_doc_articles, prefix: @prefix) do
      remove(:binding_instance_id)
    end
  end
end
