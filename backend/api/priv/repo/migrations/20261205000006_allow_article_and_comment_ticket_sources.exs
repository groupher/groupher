defmodule GroupherServer.Repo.Migrations.AllowArticleAndCommentTicketSources do
  use Ecto.Migration

  def up do
    drop(
      constraint(:ticket_feedback_sources, :ticket_feedback_sources_post_id_fkey, prefix: "cms")
    )

    alter table(:ticket_feedback_sources, prefix: "cms") do
      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all))
      add(:comment_id, references(:comments, prefix: "cms", on_delete: :delete_all))
    end

    flush()
    import Ecto.Query

    from(s in "ticket_feedback_sources", update: [set: [article_id: s.post_id]])
    |> repo().update_all([], prefix: "cms")

    create(unique_index(:ticket_feedback_sources, [:comment_id], prefix: "cms"))

    create(
      constraint(:ticket_feedback_sources, :ticket_interaction_source_target,
        prefix: "cms",
        check:
          "(article_id = post_id AND article_id IS NOT NULL AND comment_id IS NULL) OR (article_id IS NULL AND comment_id IS NOT NULL)"
      )
    )

    execute("ALTER TABLE cms.ticket_sources ALTER COLUMN post_id DROP NOT NULL")

    alter table(:ticket_sources, prefix: "cms") do
      add(:comment_id, references(:comments, prefix: "cms", on_delete: :restrict))
    end

    drop(constraint(:ticket_sources, :ticket_sources_type_check, prefix: "cms"))

    create(
      constraint(:ticket_sources, :ticket_sources_type_check,
        prefix: "cms",
        check:
          "(type IN ('post','blog','changelog','doc','ticket') AND post_id IS NOT NULL AND comment_id IS NULL) OR (type = 'comment' AND post_id IS NULL AND comment_id IS NOT NULL)"
      )
    )

    create(
      unique_index(:ticket_sources, [:ticket_id, :comment_id],
        prefix: "cms",
        where: "comment_id IS NOT NULL"
      )
    )

    create(
      index(:ticket_sources, [:comment_id, :ticket_id],
        prefix: "cms",
        where: "comment_id IS NOT NULL"
      )
    )

    execute("DROP TRIGGER ticket_source_scope_guard ON cms.ticket_sources")

    execute("""
    CREATE TRIGGER ticket_source_scope_guard BEFORE INSERT OR UPDATE OF ticket_id, type, post_id, comment_id
    ON cms.ticket_sources FOR EACH ROW WHEN (NEW.type = 'post')
    EXECUTE FUNCTION cms.ticket_source_scope_guard()
    """)

    execute("""
    CREATE FUNCTION cms.ticket_typed_source_scope_guard() RETURNS trigger LANGUAGE plpgsql AS $$
    DECLARE
      target_article uuid;
      target_thread text;
      target_community bigint;
    BEGIN
      IF TG_OP = 'UPDATE' AND ROW(OLD.ticket_id, OLD.type, OLD.post_id, OLD.comment_id)
        IS DISTINCT FROM ROW(NEW.ticket_id, NEW.type, NEW.post_id, NEW.comment_id) THEN
        RAISE EXCEPTION 'ticket_source_identity_is_immutable' USING ERRCODE = '23514', CONSTRAINT = 'ticket_source_scope_guard';
      END IF;
      SELECT b.community_id INTO target_community FROM cms.ticket_states t
        JOIN cms.article_bindings b ON b.id = t.article_binding_id
        WHERE t.article_id = NEW.ticket_id AND t.type = 'user' FOR UPDATE OF t;
      IF target_community IS NULL THEN
        RAISE EXCEPTION 'ticket_source_requires_user_ticket' USING ERRCODE = '23514', CONSTRAINT = 'ticket_source_requires_user_ticket';
      END IF;
      IF NEW.type = 'comment' THEN
        SELECT c.article_id, c.thread INTO target_article, target_thread FROM cms.comments c
          JOIN cms.comment_lifecycles l ON l.comment_id = c.id AND l.state = 'visible'
          WHERE c.id = NEW.comment_id AND NOT EXISTS (
            SELECT 1 FROM cms.comment_review_blocks r WHERE r.comment_id = c.id AND r.resolved_at IS NULL
            AND (r.community_id IS NULL OR r.community_id = target_community)
          ) FOR UPDATE OF c, l;
      ELSE
        target_article := NEW.post_id;
        target_thread := NEW.type;
      END IF;
      PERFORM b.id FROM cms.article_bindings b
        JOIN cms.articles a ON a.id = b.article_id AND a.thread = target_thread
        JOIN cms.article_lifecycles l ON l.article_id = a.id AND l.state IN ('published','archived')
        JOIN cms.article_publics p ON p.article_id = a.id
        JOIN cms.communities c ON c.id = b.community_id
        LEFT JOIN cms.community_lifecycles cl ON cl.community_id = c.id
        WHERE a.id = target_article AND b.community_id = target_community AND a.id <> NEW.ticket_id
        AND (cl.state IN ('active','read_only') OR (cl.id IS NULL AND c.pending = 0))
        AND NOT EXISTS (SELECT 1 FROM cms.trashed_articles t WHERE t.article_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM cms.article_review_blocks r WHERE r.article_id = a.id
          AND r.resolved_at IS NULL AND (r.community_id IS NULL OR r.community_id = target_community))
        AND (target_thread <> 'ticket' OR (l.state = 'published' AND EXISTS (
          SELECT 1 FROM cms.ticket_states t WHERE t.article_id = a.id AND t.type = 'user')))
        AND (target_thread <> 'doc' OR (EXISTS (SELECT 1 FROM cms.doc_tree_nodes n
          WHERE n.doc_id = a.id AND n.community_id = b.community_id AND n.stage = 'public' AND n.type = 'page')
          AND EXISTS (SELECT 1 FROM cms.article_public_bodies v WHERE v.article_id = a.id AND v.snapshot_id = p.snapshot_id)))
        FOR UPDATE OF b, l;
      IF NOT FOUND THEN
        RAISE EXCEPTION 'ticket_source_requires_visible_target' USING ERRCODE = '23514', CONSTRAINT = 'ticket_source_scope_guard';
      END IF;
      RETURN NEW;
    END;
    $$
    """)

    execute("""
    CREATE TRIGGER ticket_typed_source_scope_guard BEFORE INSERT OR UPDATE OF ticket_id,type,post_id,comment_id
    ON cms.ticket_sources FOR EACH ROW WHEN (NEW.type <> 'post') EXECUTE FUNCTION cms.ticket_typed_source_scope_guard()
    """)

    execute("""
    CREATE FUNCTION cms.article_binding_typed_ticket_source_guard() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.ticket_sources s WHERE s.post_id = OLD.article_id AND s.type <> 'post')
        OR EXISTS (SELECT 1 FROM cms.comments c JOIN cms.ticket_sources s ON s.comment_id = c.id
          WHERE c.article_id = OLD.article_id) THEN
        RAISE EXCEPTION 'article_binding_has_ticket_source' USING ERRCODE = '23514', CONSTRAINT = 'article_binding_ticket_source_guard';
      END IF;
      IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
      RETURN NEW;
    END;
    $$
    """)

    execute("""
    CREATE TRIGGER article_binding_typed_ticket_source_guard BEFORE DELETE OR UPDATE OF article_id,community_id
    ON cms.article_bindings FOR EACH ROW EXECUTE FUNCTION cms.article_binding_typed_ticket_source_guard()
    """)
  end

  def down do
    # PostgreSQL validates all existing rows before allowing a Post-only rollback.
    # A live non-Post relation must first be explicitly unlinked by its owner.
    drop(constraint(:ticket_sources, :ticket_sources_type_check, prefix: "cms"))

    create(
      constraint(:ticket_sources, :ticket_sources_type_check,
        prefix: "cms",
        check: "type = 'post'"
      )
    )

    execute("DROP TRIGGER article_binding_typed_ticket_source_guard ON cms.article_bindings")
    execute("DROP FUNCTION cms.article_binding_typed_ticket_source_guard()")
    execute("DROP TRIGGER ticket_typed_source_scope_guard ON cms.ticket_sources")
    execute("DROP FUNCTION cms.ticket_typed_source_scope_guard()")
    execute("DROP TRIGGER ticket_source_scope_guard ON cms.ticket_sources")

    execute("""
    CREATE TRIGGER ticket_source_scope_guard BEFORE INSERT OR UPDATE OF ticket_id, type, post_id
    ON cms.ticket_sources FOR EACH ROW EXECUTE FUNCTION cms.ticket_source_scope_guard()
    """)

    drop(constraint(:ticket_feedback_sources, :ticket_interaction_source_target, prefix: "cms"))
    flush()
    import Ecto.Query

    from(s in "ticket_feedback_sources", where: not is_nil(s.comment_id))
    |> repo().delete_all(prefix: "cms")

    alter table(:ticket_feedback_sources, prefix: "cms") do
      remove(:comment_id)
      remove(:article_id)
    end

    execute(
      "ALTER TABLE cms.ticket_feedback_sources ADD CONSTRAINT ticket_feedback_sources_post_id_fkey FOREIGN KEY (post_id) REFERENCES cms.articles(id) ON DELETE CASCADE"
    )

    alter table(:ticket_sources, prefix: "cms") do
      remove(:comment_id)
    end

    execute("ALTER TABLE cms.ticket_sources ALTER COLUMN post_id SET NOT NULL")
  end
end
