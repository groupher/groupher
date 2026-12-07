defmodule GroupherServer.Repo.Migrations.AnchorTicketFeedbackSources do
  use Ecto.Migration

  def up do
    create table(:ticket_feedback_sources, prefix: "cms", primary_key: false) do
      add(:post_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        primary_key: true
      )
    end

    execute("""
    INSERT INTO cms.ticket_feedback_sources (post_id)
    SELECT source_post_id FROM cms.ticket_feedback_members WHERE source_post_id IS NOT NULL
    UNION
    SELECT p.post_id FROM cms.ticket_feedback_paths p JOIN cms.articles a ON a.id = p.post_id
    """)

    execute("""
    ALTER TABLE cms.ticket_feedback_members
      DROP CONSTRAINT ticket_feedback_members_source_post_id_fkey,
      ADD CONSTRAINT ticket_feedback_members_source_post_id_fkey FOREIGN KEY (source_post_id)
        REFERENCES cms.ticket_feedback_sources (post_id) ON DELETE SET NULL
    """)
  end

  def down do
    execute("""
    ALTER TABLE cms.ticket_feedback_members
      DROP CONSTRAINT ticket_feedback_members_source_post_id_fkey,
      ADD CONSTRAINT ticket_feedback_members_source_post_id_fkey FOREIGN KEY (source_post_id)
        REFERENCES cms.articles (id) ON DELETE SET NULL
    """)

    drop(table(:ticket_feedback_sources, prefix: "cms"))
  end
end
