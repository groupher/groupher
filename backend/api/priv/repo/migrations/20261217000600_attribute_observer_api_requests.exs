defmodule GroupherServer.Repo.Migrations.AttributeObserverApiRequests do
  use Ecto.Migration

  def up do
    alter table(:api_requests, prefix: "observer") do
      add(:community_id, references(:communities, prefix: "cms", on_delete: :nilify_all))
    end

    create(
      index(:api_requests, [:environment, :community_id, :occurred_at, :id], prefix: "observer")
    )
  end

  def down do
    raise Ecto.MigrationError,
          "Observer V2 cannot be rolled back in place. Restore a verified pre-upgrade backup."
  end
end
