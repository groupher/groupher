defmodule GroupherServer.Repo.Migrations.CreateCommentAssetRefs do
  use Ecto.Migration

  def change do
    create table(:comment_asset_refs, prefix: "cms") do
      add(:comment_id, references(:comments, prefix: "cms", on_delete: :delete_all), null: false)

      add(:asset_id, references(:community_assets, prefix: "cms", on_delete: :restrict),
        null: false
      )

      add(:position, :integer, null: false)
      add(:visibility, :string, null: false, default: "inherit")
      timestamps()
    end

    create(unique_index(:comment_asset_refs, [:comment_id, :position], prefix: "cms"))
    create(index(:comment_asset_refs, [:asset_id], prefix: "cms"))

    create(
      constraint(:comment_asset_refs, :comment_asset_refs_valid_position,
        prefix: "cms",
        check: "position >= 0"
      )
    )

    create(
      constraint(:comment_asset_refs, :comment_asset_refs_valid_visibility,
        prefix: "cms",
        check: "visibility IN ('inherit','admins_only')"
      )
    )
  end
end
