defmodule GroupherServer.Repo.Migrations.CreateSearchWriterState do
  @moduledoc "记录单一写入归属及外部请求原代次，禁止未确认请求跨代接管。"
  use Ecto.Migration

  @prefix "search"

  def up do
    create table(:writer_state, prefix: @prefix, primary_key: false) do
      add(:index_name, :text, primary_key: true)
      add(:logical_index, :text, null: false)
      add(:task_namespace, :text, null: false)
      add(:mode, :text, null: false)
      add(:generation, :bigint, null: false)
      add(:operation_ref, :uuid, null: false)
      timestamps()
    end

    create(unique_index(:writer_state, [:logical_index], prefix: @prefix))

    create(
      constraint(:writer_state, :writer_state_check,
        prefix: @prefix,
        check: """
        logical_index = 'artiments' AND btrim(index_name) <> '' AND btrim(task_namespace) <> ''
        AND generation > 0 AND mode IN ('legacy','draining','owned','paused')
        AND (
          (index_name = 'legacy' AND task_namespace = 'legacy' AND mode = 'legacy' AND generation = 1)
          OR (index_name ~ '^[a-f0-9]{64}$' AND task_namespace ~ '^[a-f0-9]{64}$')
        )
        """
      )
    )

    create table(:external_attempts, prefix: @prefix, primary_key: false) do
      add(:index_name, :text, primary_key: true)
      add(:operation_ref, :uuid, primary_key: true)
      add(:suboperation_ref, :text, primary_key: true)

      add(
        :logical_index,
        references(:writer_state, column: :logical_index, type: :text, prefix: @prefix),
        null: false,
        default: "artiments"
      )

      add(:task_namespace, :text, null: false)
      add(:generation, :bigint, null: false)
      add(:action, :text, null: false)
      add(:request_digest, :text, null: false)
      add(:task_ref, :text)
      add(:state, :text, null: false)
      timestamps()
    end

    create(
      constraint(:external_attempts, :external_attempts_check,
        prefix: @prefix,
        check: """
        ((index_name = 'legacy' AND generation = 1) OR index_name ~ '^[a-f0-9]{64}$')
        AND task_namespace ~ '^[a-f0-9]{64}$' AND generation > 0 AND btrim(suboperation_ref) <> '' AND octet_length(suboperation_ref) <= 512
        AND action IN ('upsert','delete','metrics','settings')
        AND request_digest ~ '^[a-f0-9]{64}$'
        AND state IN ('prepared','submitted','confirmed','unknown','rejected')
        AND (task_ref IS NULL OR btrim(task_ref) <> '')
        AND (state NOT IN ('submitted','confirmed') OR task_ref IS NOT NULL)
        AND (state <> 'prepared' OR task_ref IS NULL)
        """
      )
    )

    create(
      unique_index(:external_attempts, [:task_namespace, :task_ref],
        prefix: @prefix,
        where: "task_ref IS NOT NULL"
      )
    )

    create(
      unique_index(
        :external_attempts,
        [:index_name, :task_namespace, :generation, :action, :request_digest],
        name: :external_attempts_pending_direct_index,
        prefix: @prefix,
        where: "suboperation_ref = 'direct' AND state IN ('unknown','submitted')"
      )
    )

    create(
      index(:external_attempts, [:index_name, :generation, :state],
        prefix: @prefix,
        where: "state IN ('prepared','submitted','unknown')"
      )
    )

    flush()
    now = DateTime.utc_now(:second)

    {1, _} =
      repo().insert_all(
        "writer_state",
        [
          %{
            index_name: "legacy",
            logical_index: "artiments",
            task_namespace: "legacy",
            generation: 1,
            operation_ref: Ecto.UUID.bingenerate(),
            mode: "legacy",
            inserted_at: now,
            updated_at: now
          }
        ],
        prefix: @prefix
      )
  end

  def down do
    execute("""
    LOCK TABLE search.writer_state, search.external_attempts IN ACCESS EXCLUSIVE MODE
    """)

    execute("""
    DO $$
    BEGIN
      IF EXISTS (SELECT 1 FROM search.external_attempts)
        OR EXISTS (SELECT 1 FROM search.writer_state
                   WHERE mode <> 'legacy' OR generation <> 1 OR index_name <> 'legacy')
        OR (SELECT count(*) FROM search.writer_state) <> 1
      THEN RAISE EXCEPTION 'Search writer rollback requires untouched legacy state';
      END IF;
    END
    $$
    """)

    drop(table(:external_attempts, prefix: @prefix))
    drop(table(:writer_state, prefix: @prefix))
  end
end
