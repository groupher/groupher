defmodule GroupherServer.Repo.Migrations.AddAnnotationImageRefs do
  use Ecto.Migration

  def change do
    alter table(:page_annotations, prefix: "cms") do
      add(:image_asset_id, references(:community_assets, prefix: "cms", on_delete: :restrict))
      add(:thumbnail_asset_id, references(:community_assets, prefix: "cms", on_delete: :restrict))
    end

    create(
      index(:page_annotations, [:image_asset_id],
        prefix: "cms",
        where: "image_asset_id IS NOT NULL"
      )
    )

    create(
      index(:page_annotations, [:thumbnail_asset_id],
        prefix: "cms",
        where: "thumbnail_asset_id IS NOT NULL"
      )
    )

    create(
      constraint(:page_annotations, :thumbnail_requires_image,
        prefix: "cms",
        check: "thumbnail_asset_id IS NULL OR image_asset_id IS NOT NULL"
      )
    )
  end
end
