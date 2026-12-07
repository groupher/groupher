defmodule GroupherServer.Repo.Migrations.ConstrainFeedbackMemberIdentities do
  use Ecto.Migration

  def up do
    execute("""
    ALTER TABLE cms.ticket_feedback_members
      ADD CONSTRAINT ticket_feedback_members_account_fk FOREIGN KEY(user_id) REFERENCES account.users(id),
      ADD COLUMN source_post_id uuid REFERENCES cms.articles(id) ON DELETE SET NULL,
      ADD CONSTRAINT ticket_feedback_members_post_identity
        CHECK (source_post_id IS NULL OR scope = 'post:' || source_post_id::text)
    """)

    # Keep the scope and member IDs until an unlink is fully withdrawn, even
    # if the source was physically removed before its worker acquired the lock.
    execute("""
    UPDATE cms.ticket_feedback_members m SET source_post_id = a.id
      FROM cms.articles a WHERE m.scope = 'post:' || a.id::text
    """)

    create(
      index(:ticket_feedback_members, [:source_post_id],
        prefix: "cms",
        where: "source_post_id IS NOT NULL"
      )
    )

    create(
      index(:ticket_feedback_changes, [:community_id, :id],
        prefix: "cms",
        where: "failed",
        name: :ticket_feedback_failed_changes
      )
    )
  end

  def down do
    drop(
      index(:ticket_feedback_changes, [:community_id, :id],
        prefix: "cms",
        name: :ticket_feedback_failed_changes
      )
    )

    drop(index(:ticket_feedback_members, [:source_post_id], prefix: "cms"))

    execute(
      "ALTER TABLE cms.ticket_feedback_members DROP COLUMN source_post_id, DROP CONSTRAINT ticket_feedback_members_account_fk"
    )
  end
end
