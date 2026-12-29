defmodule GroupherServer.Repo.Migrations.AddWidgetAppearance do
  use Ecto.Migration

  def change do
    alter table(:community_widgets, prefix: "cms") do
      add(:theme, :string, null: false, default: "system")
      add(:wallpaper, :string, null: false, default: "amber-mauve")
    end
  end
end
