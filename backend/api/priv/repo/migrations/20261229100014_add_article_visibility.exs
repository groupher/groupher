defmodule GroupherServer.Repo.Migrations.AddArticleVisibility do
  use Ecto.Migration

  def change do
    alter table(:articles, prefix: "cms") do
      add(:visibility, :text, null: false, default: "public")

      add(
        :visibility_community_id,
        references(:communities, prefix: "cms", on_delete: :nilify_all)
      )
    end

    # Deleting the source Community must leave restricted Posts closed even if a binding survives.
    create(
      constraint(:articles, :article_visibility_check,
        prefix: "cms",
        check:
          "(visibility = 'public' AND visibility_community_id IS NULL) OR (thread = 'post' AND visibility = 'admins_only')"
      )
    )

    create(
      index(:articles, [:visibility_community_id],
        prefix: "cms",
        where: "visibility = 'admins_only'"
      )
    )
  end
end
