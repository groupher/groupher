defmodule GroupherServer.Repo.Migrations.NameWidgetInstallations do
  use Ecto.Migration

  def change do
    alter table(:community_widgets, prefix: "cms") do
      add(:site_name, :string, size: 80)
    end
  end
end
