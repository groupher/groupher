defmodule GroupherServer.Repo.Migrations.CreateArticleParticipation do
  use Ecto.Migration
  import Ecto.Query, only: [from: 2]

  def up do
    create table(:article_participation_summaries, prefix: "cms", primary_key: false) do
      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        primary_key: true
      )

      add(:count, :bigint, null: false, default: 0)
      add(:coverage_from, :timestamptz, null: false)
    end

    create table(:article_participants, prefix: "cms", primary_key: false) do
      add(:id, :uuid, primary_key: true)

      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        null: false
      )

      add(:user_id, references(:users, prefix: "account", on_delete: :nilify_all))
      add(:listing_ref, :uuid)
      add(:counted, :boolean, null: false, default: false)
      add(:detached_at, :timestamptz)
    end

    create(unique_index(:article_participants, [:article_id, :user_id], prefix: "cms"))
    create(index(:article_participants, [:user_id], prefix: "cms"))

    create(
      index(:article_participants, [:detached_at],
        prefix: "cms",
        where: "detached_at IS NOT NULL"
      )
    )

    create table(:article_participation_hours, prefix: "cms") do
      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        null: false
      )

      add(:binding_id, :bigint, null: false)
      add(:hour, :timestamptz, null: false)
      add(:method, :string, null: false)
      add(:emotion, :string, null: false)
      add(:participant_key, :uuid, null: false)
    end

    create(
      unique_index(
        :article_participation_hours,
        [:article_id, :binding_id, :hour, :method, :emotion, :participant_key],
        prefix: "cms",
        name: :participation_hours_unique
      )
    )

    create(index(:article_participation_hours, [:article_id, :hour], prefix: "cms"))
    create(index(:article_participation_hours, [:hour], prefix: "cms"))

    create table(:article_participation_facts, prefix: "cms") do
      add(:article_id, references(:articles, prefix: "cms", type: :uuid, on_delete: :delete_all),
        null: false
      )

      add(:binding_id, :bigint, null: false)
      add(:hour, :timestamptz, null: false)
      add(:method, :string, null: false)
      add(:emotion, :string, null: false)
      add(:participant_key, :uuid, null: false)
      add(:fact_id, :bigint, null: false)
    end

    create(unique_index(:article_participation_facts, [:method, :fact_id], prefix: "cms"))
    create(index(:article_participation_facts, [:article_id, :hour], prefix: "cms"))
    create(index(:article_participation_facts, [:binding_id, :hour], prefix: "cms"))
    create(index(:article_participation_facts, [:participant_key], prefix: "cms"))
    create(index(:article_participation_facts, [:hour], prefix: "cms"))
    flush()

    # 既有文章仅从启用身份统计时开始有可靠去重记录。
    old_articles =
      from(a in "articles",
        where: a.thread in ["post", "blog", "changelog", "doc"],
        select: %{
          article_id: a.id,
          coverage_from: fragment("date_trunc('second', statement_timestamp())")
        }
      )

    repo().insert_all("article_participation_summaries", old_articles, prefix: "cms")
  end

  def down do
    drop(table(:article_participation_facts, prefix: "cms"))
    drop(table(:article_participation_hours, prefix: "cms"))
    drop(table(:article_participants, prefix: "cms"))
    drop(table(:article_participation_summaries, prefix: "cms"))
  end
end
