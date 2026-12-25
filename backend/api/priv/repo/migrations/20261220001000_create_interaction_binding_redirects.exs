defmodule GroupherServer.Repo.Migrations.CreateInteractionBindingRedirects do
  use Ecto.Migration

  def change do
    create table(:analysis_interaction_binding_redirects, prefix: "cms", primary_key: false) do
      add(:source_binding_ref, :bigint, primary_key: true)
      add(:destination_binding_ref, :bigint, null: false)

      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        null: false
      )
    end

    create(
      index(:analysis_interaction_binding_redirects, [:destination_binding_ref], prefix: "cms")
    )

    create(index(:analysis_interaction_binding_redirects, [:article_id], prefix: "cms"))

    create(
      constraint(
        :analysis_interaction_binding_redirects,
        :interaction_binding_redirect_difference,
        prefix: "cms",
        check: "source_binding_ref <> destination_binding_ref"
      )
    )
  end
end
