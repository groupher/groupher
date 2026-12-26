defmodule GroupherServer.Repo.Migrations.CreatePendingPostPublications do
  use Ecto.Migration

  def change do
    create table(:pending_post_publications, prefix: "cms", primary_key: false) do
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all),
        primary_key: true
      )

      add(
        :scope_ref,
        references(:binding_instances, type: :bigint, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:selection_operation_ref, :uuid, null: false)
    end
  end
end
