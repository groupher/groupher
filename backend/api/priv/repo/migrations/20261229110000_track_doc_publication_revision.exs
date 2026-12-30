defmodule GroupherServer.Repo.Migrations.TrackDocPublicationRevision do
  use Ecto.Migration

  def up do
    alter table(:articles, prefix: "cms") do
      add(:doc_publication_revision, :bigint, null: false, default: 0)
    end

    # 切换前已有的候选缺少可证明的入队基线。保留候选，禁止把迁移时的公开头当成已审版本。
    alter table(:docs_queue_articles, prefix: "cms") do
      add(:base_publication_revision, :bigint)
    end

    execute("""
    CREATE FUNCTION cms.advance_doc_publication_revision() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF TG_OP = 'UPDATE' AND NEW.snapshot_id IS NOT DISTINCT FROM OLD.snapshot_id THEN
        RETURN NULL;
      END IF;
      UPDATE cms.articles SET doc_publication_revision = doc_publication_revision + 1
        WHERE id = CASE WHEN TG_OP = 'DELETE' THEN OLD.article_id ELSE NEW.article_id END
          AND thread = 'doc';
      RETURN NULL;
    END $$;
    """)

    execute("""
    CREATE TRIGGER advance_doc_publication_revision
    AFTER INSERT OR UPDATE OF snapshot_id OR DELETE ON cms.article_publics
    FOR EACH ROW EXECUTE FUNCTION cms.advance_doc_publication_revision()
    """)
  end

  def down do
    execute("DROP TRIGGER advance_doc_publication_revision ON cms.article_publics")
    execute("DROP FUNCTION cms.advance_doc_publication_revision()")

    alter table(:docs_queue_articles, prefix: "cms") do
      remove(:base_publication_revision)
    end

    alter table(:articles, prefix: "cms") do
      remove(:doc_publication_revision)
    end
  end
end
