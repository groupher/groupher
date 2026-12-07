defmodule GroupherServer.Repo.Migrations.CreateTicketDependencies do
  use Ecto.Migration

  def change do
    create table(:ticket_dependencies, prefix: "cms", primary_key: false) do
      add(:id, :uuid, primary_key: true)

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      for field <- [:predecessor_id, :successor_id] do
        add(
          field,
          references(:ticket_states,
            column: :article_id,
            type: :uuid,
            prefix: "cms",
            on_delete: :delete_all
          ),
          null: false
        )
      end

      add(:predecessor_endpoint, :string, null: false)
      add(:successor_endpoint, :string, null: false)
      timestamps()
    end

    create(
      unique_index(
        :ticket_dependencies,
        [:predecessor_id, :predecessor_endpoint, :successor_id, :successor_endpoint],
        prefix: "cms",
        name: :ticket_dependencies_edge_index
      )
    )

    create(index(:ticket_dependencies, [:successor_id], prefix: "cms"))
    create(index(:ticket_dependencies, [:community_id], prefix: "cms"))

    create(
      constraint(:ticket_dependencies, :valid_ticket_dependency,
        prefix: "cms",
        check:
          "predecessor_id <> successor_id AND predecessor_endpoint IN ('start','finish') AND successor_endpoint IN ('start','finish')"
      )
    )
  end
end
