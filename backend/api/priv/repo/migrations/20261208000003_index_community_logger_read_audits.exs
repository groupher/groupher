defmodule GroupherServer.Repo.Migrations.IndexCommunityLoggerReadAudits do
  use Ecto.Migration

  def change do
    create(index(:logger_read_audits, [:community_id, :occurred_at, :event_id], prefix: "cms"))
  end
end
