defmodule GroupherServer.Repo.Migrations.AddImportNavigationBaseline do
  use Ecto.Migration

  def change do
    alter table(:import_navigation_mappings, prefix: "cms") do
      add(:navigation_baseline, :map)
    end
  end
end
