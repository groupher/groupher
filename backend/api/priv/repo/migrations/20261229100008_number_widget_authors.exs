defmodule GroupherServer.Repo.Migrations.NumberWidgetAuthors do
  use Ecto.Migration

  def up do
    create table(:widget_author_numbers, primary_key: false, prefix: "cms") do
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all),
        null: false,
        primary_key: true
      )

      add(:user_id, references(:users, prefix: "accounts"), null: false, primary_key: true)
      add(:number, :integer, null: false)
    end

    create(unique_index(:widget_author_numbers, [:article_id, :number], prefix: "cms"))

    alter table(:widget_submissions, prefix: "cms") do
      add(:author_number, :integer)
    end

    execute("""
    WITH speeches AS (
      SELECT s.id, COALESCE(s.article_id, c.article_id) AS root, u.id AS author
      FROM cms.widget_submissions s
      LEFT JOIN cms.articles a ON a.id = s.article_id
      LEFT JOIN cms.authors p ON p.id = a.author_id
      LEFT JOIN cms.comments c ON c.id = s.comment_id
      JOIN accounts.users u ON u.id = COALESCE(p.user_id, c.author_id) AND u.type = 'anonymous'
    ), numbered AS (
      SELECT root, author, row_number() OVER (PARTITION BY root ORDER BY min(id)) AS number
      FROM speeches GROUP BY root, author
    ), assigned AS (
      INSERT INTO cms.widget_author_numbers (article_id, user_id, number)
      SELECT root, author, number FROM numbered RETURNING *
    )
    UPDATE cms.widget_submissions s SET author_number = n.number
    FROM speeches x JOIN assigned n ON n.article_id = x.root AND n.user_id = x.author
    WHERE s.id = x.id
    """)
  end

  def down do
    alter(table(:widget_submissions, prefix: "cms"), do: remove(:author_number))
    drop(table(:widget_author_numbers, prefix: "cms"))
  end
end
