defmodule GroupherServer.Repo.Migrations.ScopeTrashedDocArticles do
  use Ecto.Migration

  @prefix "cms"
  @owner :docs_cutover_trashed_doc_action_owner_fkey

  def up do
    alter table(:trashed_doc_articles, prefix: @prefix) do
      add(:collection_id, :uuid)
    end

    # 每条文章记录必须对应同一操作中的正式页面。缺失或歧义时中止迁移。
    execute("""
    UPDATE cms.trashed_doc_articles AS article
    SET collection_id = (
      SELECT node.collection_id
      FROM cms.trashed_doc_tree_nodes AS node
      WHERE node.trash_action_id = article.trash_action_id
        AND node.community_id = article.community_id
        AND node.doc_id = article.article_id
        AND node.type = 'page'
    )
    """)

    alter table(:trashed_doc_articles, prefix: @prefix) do
      modify(:collection_id, :uuid, null: false)
    end

    drop(constraint(:trashed_doc_articles, @owner, prefix: @prefix))

    execute("""
    ALTER TABLE cms.trashed_doc_articles
    ADD CONSTRAINT docs_cutover_trashed_doc_action_owner_fkey
    FOREIGN KEY (trash_action_id, community_id, collection_id)
    REFERENCES cms.docs_trash_scopes(trash_action_id, community_id, collection_id)
    ON DELETE RESTRICT
    """)

    drop(index(:trashed_doc_articles, [:article_id], prefix: @prefix))
    create(index(:trashed_doc_articles, [:article_id], prefix: @prefix))
    create(unique_index(:trashed_doc_articles, [:collection_id, :article_id], prefix: @prefix))
  end

  def down do
    drop(index(:trashed_doc_articles, [:collection_id, :article_id], prefix: @prefix))
    drop(index(:trashed_doc_articles, [:article_id], prefix: @prefix))
    create(unique_index(:trashed_doc_articles, [:article_id], prefix: @prefix))
    drop(constraint(:trashed_doc_articles, @owner, prefix: @prefix))

    execute("""
    ALTER TABLE cms.trashed_doc_articles
    ADD CONSTRAINT docs_cutover_trashed_doc_action_owner_fkey
    FOREIGN KEY (trash_action_id, community_id)
    REFERENCES cms.trash_actions(id, community_id) ON DELETE RESTRICT
    """)

    alter table(:trashed_doc_articles, prefix: @prefix) do
      remove(:collection_id)
    end
  end
end
