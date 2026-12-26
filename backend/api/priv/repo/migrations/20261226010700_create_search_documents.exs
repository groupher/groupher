defmodule GroupherServer.Repo.Migrations.CreateSearchDocuments do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  @prefix "search"

  def up do
    execute("CREATE SCHEMA search")

    create table(:documents, prefix: @prefix, primary_key: false) do
      add(:type, :text, primary_key: true)
      add(:thread, :text, primary_key: true)
      add(:resource_ref, :text, primary_key: true)
      add(:scope_ref, :bigint, primary_key: true)
      add(:article_id, :uuid, null: false)
      add(:community_ref, :text, null: false)
      add(:article_revision, :bigint, null: false)
      add(:binding_revision, :bigint, null: false)
      add(:resource_revision, :bigint, null: false)
      add(:state, :text, null: false)
      add(:title, :text)
      add(:plain_text, :text)
      add(:snapshot_id, :uuid)
      add(:body_version, :bigint)
      add(:body_hash, :text)
      timestamps()
    end

    create(
      constraint(:documents, :documents_identity_check,
        prefix: @prefix,
        check: """
        scope_ref > 0 AND btrim(community_ref) <> ''
        AND thread IN ('post','blog','changelog','doc')
        AND (
          (type = 'article' AND resource_ref = article_id::text)
          OR (type = 'comment' AND resource_ref ~ '^[1-9][0-9]{0,18}$'
              AND resource_ref::numeric <= 9223372036854775807)
        )
        """
      )
    )

    create(
      constraint(:documents, :documents_revision_check,
        prefix: @prefix,
        check: """
        article_revision > 0 AND binding_revision > 0 AND resource_revision > 0
        AND (type <> 'article' OR resource_revision = article_revision)
        """
      )
    )

    create(
      constraint(:documents, :documents_content_check,
        prefix: @prefix,
        check: """
        (state IN ('withdrawn', 'deleted') AND title IS NULL AND plain_text IS NULL
          AND snapshot_id IS NULL AND body_version IS NULL AND body_hash IS NULL)
        OR (state = 'active' AND plain_text IS NOT NULL AND (
          (type = 'article' AND title IS NOT NULL AND snapshot_id IS NOT NULL
            AND body_version IS NULL AND body_hash IS NULL)
          OR (type = 'comment' AND title IS NULL AND snapshot_id IS NULL
            AND body_version IS NOT NULL AND body_version > 0
            AND body_hash IS NOT NULL AND body_hash ~ '^[a-f0-9]{64}$')
        ))
        """
      )
    )

    create(
      index(:documents, [:article_id, :scope_ref, :type, :thread, :resource_ref],
        prefix: @prefix,
        name: :documents_scope_index
      )
    )

    create(
      index(:documents, [:community_ref, :type, :thread],
        prefix: @prefix,
        name: :documents_active_index,
        where: "state = 'active'"
      )
    )

    create table(:index_state, prefix: @prefix, primary_key: false) do
      add(:index_name, :text, primary_key: true)
      add(:rebuild_id, :uuid, null: false)
      add(:state, :text, null: false)
      timestamps()
    end

    create(
      constraint(:index_state, :index_state_check,
        prefix: @prefix,
        check: "index_name = 'artiments' AND state IN ('ready', 'rebuilding')"
      )
    )

    flush()
    now = DateTime.utc_now(:second)

    {1, _} =
      repo().insert_all(
        "index_state",
        [
          %{
            index_name: "artiments",
            rebuild_id: Ecto.UUID.bingenerate(),
            state: "ready",
            inserted_at: now,
            updated_at: now
          }
        ],
        prefix: @prefix
      )
  end

  def down do
    documents = from(d in "documents", prefix: ^@prefix)

    state =
      repo().one(
        from(i in "index_state",
          prefix: ^@prefix,
          where: i.index_name == "artiments",
          select: i.state,
          lock: "FOR UPDATE"
        )
      )

    if state != "ready" or repo().exists?(documents) do
      raise "Search 存在文档、删除保护或重建任务，禁止回滚"
    end

    drop(table(:index_state, prefix: @prefix))
    drop(table(:documents, prefix: @prefix))
    execute("DROP SCHEMA search RESTRICT")
  end
end
