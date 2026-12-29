defmodule GroupherServer.Repo.Migrations.ScopeWidgetAssetUploads do
  use Ecto.Migration

  def change do
    alter table(:community_assets, prefix: "cms") do
      add(:requires_reader_access, :boolean, null: false, default: false)
    end

    alter table(:asset_uploads, prefix: "cms") do
      add(:widget_id, references(:community_widgets, prefix: "cms", on_delete: :nilify_all))
      add(:submission_command_id, :uuid)
    end

    create(
      index(:asset_uploads, [:widget_id, :uploader_id, :submission_command_id],
        prefix: "cms",
        where: "submission_command_id IS NOT NULL"
      )
    )
  end
end
