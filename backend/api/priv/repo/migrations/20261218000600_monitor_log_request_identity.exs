defmodule GroupherServer.Repo.Migrations.MonitorLogRequestIdentity do
  use Ecto.Migration

  def change do
    rename(table(:log_events, prefix: "monitor"), :http_request_id, to: :request_id)
  end
end
