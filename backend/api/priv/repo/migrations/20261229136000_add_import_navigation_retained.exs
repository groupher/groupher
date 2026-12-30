defmodule GroupherServer.Repo.Migrations.AddImportNavigationRetained do
  use Ecto.Migration

  def change do
    alter table(:import_navigation_mappings, prefix: "cms") do
      add(:retained, :map)
    end
  end
end
