defmodule GroupherServer.Repo.Migrations.IndexSearchDocumentReconciliation do
  use Ecto.Migration

  def change do
    create(index(:search_document_keys, [:updated_at, :id], prefix: "cms"))
  end
end
