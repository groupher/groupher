defmodule GroupherServer.Repo.Migrations.CreateObserverMcpProductLinks do
  use Ecto.Migration

  def change do
    create table(:mcp_product_links, primary_key: false, prefix: "observer") do
      add(:id, :uuid, primary_key: true)

      add(
        :finding_id,
        references(:findings,
          prefix: "observer",
          column: :finding_id,
          type: :uuid,
          on_delete: :delete_all
        ),
        null: false
      )

      add(
        :community_id,
        references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(
        :target_ref,
        references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        null: false
      )

      add(:community_slug, :string, null: false)
      add(:product_type, :string, null: false)
      add(:target_inner_id, :bigint, null: false)
      timestamps(updated_at: false)
    end

    create(
      unique_index(:mcp_product_links, [:finding_id, :community_id, :product_type, :target_ref],
        prefix: "observer",
        name: :mcp_product_links_unique_target
      )
    )

    create(
      unique_index(:mcp_product_links, [:finding_id, :community_id],
        prefix: "observer",
        where: "product_type = 'feedback_post'",
        name: :mcp_product_links_one_post
      )
    )

    create(index(:mcp_product_links, [:community_id], prefix: "observer"))
    create(index(:mcp_product_links, [:target_ref], prefix: "observer"))

    create(
      constraint(:mcp_product_links, :mcp_product_links_type,
        prefix: "observer",
        check: "product_type IN ('feedback_post', 'roadmap', 'changelog')"
      )
    )
  end
end
