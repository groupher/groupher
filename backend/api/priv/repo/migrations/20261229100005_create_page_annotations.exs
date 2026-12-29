defmodule GroupherServer.Repo.Migrations.CreatePageAnnotations do
  use Ecto.Migration

  def change do
    create table(:page_annotations, prefix: "cms") do
      add(
        :working_copy_id,
        references(:article_working_copies, prefix: "cms", type: :uuid, on_delete: :delete_all)
      )

      add(
        :snapshot_id,
        references(:article_snapshots, prefix: "cms", type: :uuid, on_delete: :delete_all)
      )

      add(:comment_id, references(:comments, prefix: "cms", on_delete: :delete_all))
      add(:item_key, :text, null: false)
      add(:position, :integer, null: false)
      add(:note, :text, null: false)
      add(:anchor, :map, null: false)
      add(:visibility, :string, null: false)
      timestamps()
    end

    create(
      constraint(:page_annotations, :page_annotations_owner,
        prefix: "cms",
        check: "num_nonnulls(working_copy_id,snapshot_id,comment_id) = 1"
      )
    )

    create(
      constraint(:page_annotations, :page_annotations_content,
        prefix: "cms",
        check:
          "position >= 0 AND length(trim(note)) > 0 AND visibility IN ('inherit','admins_only')"
      )
    )

    for owner <- [:working_copy_id, :snapshot_id, :comment_id] do
      create(
        unique_index(:page_annotations, [owner, :item_key],
          prefix: "cms",
          where: "#{owner} IS NOT NULL"
        )
      )
    end
  end
end
