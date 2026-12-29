defmodule GroupherServer.Repo.Migrations.RenameInteractionRetryWorkType do
  use Ecto.Migration

  def change do
    rename(table(:interaction_retries, prefix: "cms"), :work_kind, to: :work_type)

    rename(
      index(:interaction_retries, [:work_kind, :work_id, :generation], prefix: "cms"),
      to: "interaction_retries_work_type_work_id_generation_index"
    )
  end
end
