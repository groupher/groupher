defmodule GroupherServer.Repo.Migrations.AllowUnpublishedRoadmapProductLinks do
  use Ecto.Migration

  def change do
    alter table(:mcp_product_links, prefix: "observer") do
      modify(:target_inner_id, :bigint, null: true, from: {:bigint, null: false})
    end

    create(
      constraint(:mcp_product_links, :mcp_product_links_target_identifier,
        prefix: "observer",
        check: "product_type = 'roadmap' OR target_inner_id IS NOT NULL"
      )
    )
  end
end
