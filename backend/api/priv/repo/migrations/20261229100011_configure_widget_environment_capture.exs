defmodule GroupherServer.Repo.Migrations.ConfigureWidgetEnvironmentCapture do
  use Ecto.Migration

  def change do
    alter table(:community_widgets, prefix: "cms") do
      add(:capture_environment, :boolean, null: false, default: false)
    end
  end
end
