defmodule GroupherServer.Repo.Migrations.IndexInteractionPublicationRetention do
  use Ecto.Migration

  def change do
    create(index(:interaction_publications, [:published_at, :id], prefix: "cms"))
  end
end
