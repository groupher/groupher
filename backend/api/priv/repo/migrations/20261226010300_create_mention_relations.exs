defmodule GroupherServer.Repo.Migrations.CreateMentionRelations do
  @moduledoc """
  独立建立当前引用及直接提及凭据。旧图及其消费入口留待统一切换。
  """

  use Ecto.Migration

  @prefix "cms"
  @sources ~w(source_article_id source_comment_id)a
  @targets ~w(target_article_id target_comment_id target_user_id normalized_url)a
  @uuid "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"

  def up do
    create_relations()
    create_relation_indexes()
    create_receipts()
  end

  def down do
    execute("LOCK TABLE cms.mention_relations, cms.mention_receipts IN ACCESS EXCLUSIVE MODE")

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM cms.mention_relations)
         OR EXISTS (SELECT 1 FROM cms.mention_receipts) THEN
        RAISE EXCEPTION 'mention relations or receipts are not empty';
      END IF;
    END
    $$
    """)

    drop(table(:mention_receipts, prefix: @prefix))
    drop(table(:mention_relations, prefix: @prefix))
  end

  defp create_relations do
    create table(:mention_relations, prefix: @prefix, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:source_article_id, references(:articles, type: :uuid, on_delete: :restrict))
      add(:source_parent_id, :uuid)

      add(
        :source_comment_id,
        references(:comments, with: [source_parent_id: :article_id], on_delete: :restrict)
      )

      add(:source_binding_ref, :bigint)

      add(:target_article_id, references(:articles, type: :uuid, on_delete: :restrict))
      add(:target_parent_id, :uuid)

      add(
        :target_comment_id,
        references(:comments, with: [target_parent_id: :article_id], on_delete: :restrict)
      )

      add(:target_binding_ref, :bigint)

      add(:target_user_id, references(:users, prefix: "accounts", on_delete: :restrict))
      add(:normalized_url, :text)
      add(:reference_type, :text, null: false)
      add(:snapshot_id, :uuid)
      add(:comment_version, :integer)
      add(:comment_body_hash, :text)
      add(:first_seen_at, :timestamptz, null: false)
      add(:occurrences_count, :integer, null: false)
      add(:positions, :map, null: false)
      timestamps()
    end

    relation_check(:mention_relations_source_check, """
    num_nonnulls(source_article_id, source_comment_id) = 1
    AND (source_comment_id IS NULL) = (source_parent_id IS NULL)
    AND (source_comment_id IS NULL OR source_binding_ref IS NOT NULL)
    AND (source_binding_ref IS NULL OR source_binding_ref > 0)
    AND ((source_article_id IS NOT NULL AND snapshot_id IS NOT NULL
          AND comment_version IS NULL AND comment_body_hash IS NULL)
      OR (source_comment_id IS NOT NULL AND snapshot_id IS NULL
          AND comment_version IS NOT NULL AND comment_version > 0
          AND comment_body_hash IS NOT NULL AND comment_body_hash <> ''))
    """)

    relation_check(:mention_relations_target_check, """
    num_nonnulls(target_article_id, target_comment_id, target_user_id, normalized_url) = 1
    AND (target_comment_id IS NULL) = (target_parent_id IS NULL)
    AND (target_comment_id IS NULL OR target_binding_ref IS NOT NULL)
    AND (target_binding_ref IS NULL OR (target_binding_ref > 0 AND (target_article_id IS NOT NULL OR target_parent_id IS NOT NULL)))
    AND reference_type IN ('inline_mention', 'link')
    AND (normalized_url IS NULL OR
         (reference_type = 'link' AND octet_length(normalized_url) BETWEEN 1 AND 1200))
    """)

    relation_check(:mention_relations_positions_check, """
    CASE WHEN jsonb_typeof(positions -> 'items') = 'array'
      THEN occurrences_count > 0 AND occurrences_count = jsonb_array_length(positions -> 'items')
      ELSE FALSE END
    """)
  end

  defp relation_check(name, check) do
    create(constraint(:mention_relations, name, prefix: @prefix, check: check))
  end

  defp create_relation_indexes do
    for source <- @sources, target <- @targets do
      fields = [
        source,
        "coalesce(source_binding_ref, 0)",
        "coalesce(target_binding_ref, 0)",
        :reference_type,
        target
      ]

      create(
        unique_index(:mention_relations, fields,
          prefix: @prefix,
          name: "mention_relations_#{source}_#{target}_uniq",
          where: "#{source} IS NOT NULL AND #{target} IS NOT NULL"
        )
      )
    end

    for field <- @sources ++ @targets do
      create(
        index(:mention_relations, [field, "first_seen_at DESC", "id DESC"],
          prefix: @prefix,
          name: "mention_relations_#{field}_page",
          where: "#{field} IS NOT NULL"
        )
      )
    end

    for field <- [:source_binding_ref, :target_binding_ref] do
      create(
        index(:mention_relations, [field],
          prefix: @prefix,
          where: "#{field} IS NOT NULL"
        )
      )
    end
  end

  defp create_receipts do
    create table(:mention_receipts, prefix: @prefix, primary_key: false) do
      add(:instance_id, :uuid, primary_key: true)
      add(:scope_type, :text, primary_key: true)
      add(:scope_ref, :bigint, primary_key: true)
      add(:source_type, :text, null: false)
      add(:source_ref, :text, null: false)
      add(:recipient_id, :bigint, null: false)
      add(:occurrence_type, :text, null: false)
      add(:occurrence_ref, :text, null: false)
      add(:selection_ref, :text, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:revoked_at, :timestamptz)
      add(:withdrawn_at, :timestamptz)
      timestamps()
    end

    create(
      constraint(:mention_receipts, :mention_receipts_scope_check,
        prefix: @prefix,
        check: """
        (scope_type = 'binding' AND scope_ref > 0)
        OR (scope_type = 'shared' AND scope_ref = 0 AND source_type = 'doc')
        """
      )
    )

    create(
      constraint(:mention_receipts, :mention_receipts_identity_check,
        prefix: @prefix,
        check: """
        recipient_id > 0
        AND ((source_type IN ('post', 'blog', 'changelog', 'doc')
              AND source_ref ~ '#{@uuid}' AND selection_ref ~ '#{@uuid}'
              AND occurrence_type IN ('publication', 'edit') AND occurrence_ref ~ '#{@uuid}')
          OR (source_type = 'comment' AND source_ref ~ '^[1-9][0-9]{0,18}$'
              AND (octet_length(source_ref) < 19 OR source_ref COLLATE "C" <= '9223372036854775807')
              AND selection_ref ~ '^[1-9][0-9]{0,9}$'
              AND (octet_length(selection_ref) < 10 OR selection_ref COLLATE "C" <= '2147483647')
              AND ((occurrence_type = 'comment' AND occurrence_ref = source_ref)
                OR (occurrence_type = 'edit' AND occurrence_ref ~ '#{@uuid}'))))
        """
      )
    )

    create(index(:mention_receipts, [:occurrence_type, :occurrence_ref], prefix: @prefix))
  end
end
