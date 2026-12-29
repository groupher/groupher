defmodule GroupherServer.Repo.Migrations.CreateWidgetSubmissions do
  use Ecto.Migration

  def change do
    create table(:widget_submissions, prefix: "cms") do
      add(:widget_id, references(:community_widgets, prefix: "cms", on_delete: :nilify_all))
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all))
      add(:comment_id, references(:comments, prefix: "cms", on_delete: :delete_all))
      add(:origin, :text, null: false)
      add(:path, :text, null: false)
      add(:environment, :map)
      timestamps()
    end

    create(
      constraint(:widget_submissions, :widget_submissions_one_speech,
        prefix: "cms",
        check: "num_nonnulls(article_id, comment_id) = 1"
      )
    )

    create(
      unique_index(:widget_submissions, [:article_id],
        prefix: "cms",
        where: "article_id IS NOT NULL"
      )
    )

    create(
      unique_index(:widget_submissions, [:comment_id],
        prefix: "cms",
        where: "comment_id IS NOT NULL"
      )
    )

    create(index(:widget_submissions, [:widget_id, :inserted_at], prefix: "cms"))
  end
end
