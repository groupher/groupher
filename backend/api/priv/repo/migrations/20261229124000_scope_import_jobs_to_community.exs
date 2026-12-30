defmodule GroupherServer.Repo.Migrations.ScopeImportJobsToCommunity do
  use Ecto.Migration
  import Ecto.Query

  @prefix "cms"

  def up do
    # 停止受理并排空执行队列后切换。先锁定历史事实，再搬迁目标。
    alter table(:import_jobs, prefix: @prefix) do
      add(:command_id, :uuid)
      add(:expires_at, :timestamptz)
      add(:plan_revision, :integer, null: false, default: 0)
      add(:dataset_digest, :string)
      add(:source_revision, :string)
      add(:retryable, :boolean, null: false, default: false)
    end

    create(unique_index(:import_jobs, [:id, :community_id], prefix: @prefix))
    create_targets()
    create_attempts()
    flush()

    jobs = from(j in "import_jobs", prefix: "cms")

    if repo().exists?(
         from(j in jobs, where: j.status not in ["completed", "failed", "cancelled"])
       ) do
      raise "请先排空所有在途 Docs 导入任务"
    end

    history =
      from(j in jobs,
        select: %{
          job_id: j.id,
          community_id: j.community_id,
          plan_revision: 1,
          target_key: j.preview_ref,
          collection_id: j.collection_id,
          target_revision: j.target_revision,
          target_tree: j.target_tree,
          preview_ref: j.preview_ref,
          bad_smells: j.bad_smells,
          counts: j.counts,
          inserted_at: j.inserted_at,
          updated_at: j.updated_at
        }
      )

    {copied, _} = repo().insert_all("import_job_targets", history, prefix: @prefix)
    {updated, _} = repo().update_all(jobs, set: [plan_revision: 1])
    if copied != updated, do: raise("导入目标迁移数量不一致")

    repo().update_all(from(j in jobs, update: [set: [expires_at: j.inserted_at]]), [])

    drop(
      index(:import_jobs, [:community_id, :collection_id, :preview_ref],
        prefix: @prefix,
        name: :import_jobs_preview_index
      )
    )

    drop(constraint(:import_jobs, :import_jobs_collection_fk, prefix: @prefix))
    drop(constraint(:import_jobs, :import_jobs_status_check, prefix: @prefix))

    alter table(:import_jobs, prefix: @prefix) do
      remove(:collection_id)
      remove(:preview_ref)
      remove(:target_tree)
      remove(:target_revision)
      remove(:bad_smells)
      remove(:counts)
      modify(:expires_at, :timestamptz, null: false)
      modify(:dataset_ref, :string, null: true)
      modify(:status, :string, null: false, default: "analyzing")
    end

    create(
      unique_index(:import_jobs, [:community_id, :actor_id, :connection_id, :command_id],
        prefix: @prefix,
        name: :import_jobs_command_index
      )
    )

    create(
      constraint(:import_jobs, :import_jobs_status_check,
        prefix: @prefix,
        check:
          "status IN ('analyzing','reviewing','processing','applying','completed','failed','cancelled','expired') AND (command_id IS NOT NULL OR status IN ('completed','failed','cancelled'))"
      )
    )
  end

  defp create_targets do
    create table(:import_job_targets, prefix: @prefix) do
      add(:community_id, :bigint, null: false)

      add(
        :job_id,
        references(:import_jobs,
          prefix: @prefix,
          with: [community_id: :community_id],
          on_delete: :delete_all
        ),
        null: false
      )

      add(:plan_revision, :integer, null: false)
      add(:target_key, :string, null: false)

      add(
        :collection_id,
        references(:docs_collections,
          prefix: @prefix,
          type: :uuid,
          with: [community_id: :community_id],
          name: :import_job_targets_collection_fk
        )
      )

      add(:new_collection_spec, :map)
      add(:target_revision, :text)
      add(:target_tree, :map)
      add(:preview_ref, :string)
      add(:bad_smells, {:array, :map})
      add(:counts, :map)
      timestamps()
    end

    create(
      unique_index(:import_job_targets, [:job_id, :plan_revision, :target_key], prefix: @prefix)
    )

    create(
      unique_index(:import_job_targets, [:job_id, :plan_revision, :collection_id],
        prefix: @prefix
      )
    )

    create(index(:import_job_targets, [:community_id, :collection_id], prefix: @prefix))

    create(
      constraint(:import_job_targets, :import_job_targets_binding,
        prefix: @prefix,
        check: "plan_revision > 0 AND ((collection_id IS NULL) <> (new_collection_spec IS NULL))"
      )
    )
  end

  defp create_attempts do
    create table(:import_job_attempts, prefix: @prefix) do
      add(:job_id, references(:import_jobs, prefix: @prefix, on_delete: :delete_all), null: false)
      add(:phase, :string, null: false)
      add(:attempt, :integer, null: false)
      add(:plan_revision, :integer, null: false)
      add(:unit_id, :uuid)
      add(:command_id, :uuid, null: false)
      add(:instance_id, :string, null: false)
      add(:subject, :string)
      add(:status, :string, null: false)
      timestamps()
    end

    create(unique_index(:import_job_attempts, [:instance_id], prefix: @prefix))
    create(unique_index(:import_job_attempts, [:job_id, :command_id], prefix: @prefix))

    create(
      unique_index(:import_job_attempts, [:job_id, :phase, :attempt],
        prefix: @prefix,
        where: "unit_id IS NULL"
      )
    )

    create(
      unique_index(:import_job_attempts, [:job_id, :phase, :plan_revision, :unit_id, :attempt],
        prefix: @prefix,
        where: "unit_id IS NOT NULL"
      )
    )

    create(
      constraint(:import_job_attempts, :import_job_attempts_scope,
        prefix: @prefix,
        check:
          "attempt > 0 AND ((phase = 'analyze' AND plan_revision = 0 AND unit_id IS NULL) OR (phase = 'apply' AND plan_revision > 0 AND unit_id IS NOT NULL))"
      )
    )

    create(
      constraint(:import_job_attempts, :import_job_attempts_status,
        prefix: @prefix,
        check:
          "(status = 'pending' AND subject IS NULL) OR (status IN ('claimed','completed') AND subject IS NOT NULL) OR status = 'failed'"
      )
    )
  end

  def down do
    raise "请通过切换前的备份恢复社区级导入任务"
  end
end
