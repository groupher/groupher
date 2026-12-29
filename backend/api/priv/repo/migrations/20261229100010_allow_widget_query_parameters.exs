defmodule GroupherServer.Repo.Migrations.AllowWidgetQueryParameters do
  use Ecto.Migration

  def change do
    alter table(:community_widgets, prefix: "cms") do
      add(:url_query_allowlist, {:array, :string}, default: [], null: false)
    end
  end
end
