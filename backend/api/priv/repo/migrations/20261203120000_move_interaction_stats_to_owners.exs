defmodule GroupherServer.Repo.Migrations.MoveInteractionStatsToOwners do
  use Ecto.Migration

  def up do
    for thread <- [:post, :blog, :doc, :changelog] do
      alter table(:"#{thread}_reaction_infos", prefix: "cms") do
        add(:interaction_snapshot_at, :timestamptz)
      end
    end

    drop(table(:article_emotion_counts, prefix: "cms"))
    drop(constraint(:article_stats, :article_stats_non_negative_counts, prefix: "cms"))

    alter table(:article_stats, prefix: "cms") do
      remove(:upvotes_count)
      remove(:collects_count)
      remove(:interaction_revision)
    end

    create(
      constraint(:article_stats, :article_stats_view_counts,
        prefix: "cms",
        check: "views >= 0 AND views_revision >= 0"
      )
    )
  end

  def down do
    raise "Restore the pre-cutover application and database together"
  end
end
