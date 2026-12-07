defmodule GroupherServer.Repo.Migrations.CreateMemberPreviewBatches do
  use Ecto.Migration

  def change do
    create table(:member_preview_batches, prefix: "cms") do
      add(:article_id, references(:articles, type: :uuid, prefix: "cms", on_delete: :delete_all))
      add(:comment_id, references(:comments, prefix: "cms", on_delete: :delete_all))
      add(:type, :string, null: false)
      add(:emotion, :string)
      add(:batch_id, :uuid, null: false)
      add(:job_id, :bigint, null: false)
      add(:available_at, :timestamptz, null: false)
    end

    create(
      constraint(:member_preview_batches, :member_preview_target,
        prefix: "cms",
        check: "num_nonnulls(article_id, comment_id) = 1"
      )
    )

    create(
      constraint(:member_preview_batches, :member_preview_reaction,
        prefix: "cms",
        check: """
        type IN ('upvote', 'collect', 'emotion')
        AND ((type = 'emotion') = (emotion IS NOT NULL))
        AND (type <> 'collect' OR article_id IS NOT NULL)
        AND (emotion IS NULL OR emotion IN ('downvote','beer','heart','biceps','orz','confused','pill','popcorn'))
        """
      )
    )

    create(unique_index(:member_preview_batches, [:batch_id], prefix: "cms"))
    create(index(:member_preview_batches, [:available_at], prefix: "cms"))

    for target <- [:article_id, :comment_id] do
      create(
        unique_index(:member_preview_batches, [target, :type],
          prefix: "cms",
          where: "#{target} IS NOT NULL AND emotion IS NULL"
        )
      )

      create(
        unique_index(:member_preview_batches, [target, :type, :emotion],
          prefix: "cms",
          where: "#{target} IS NOT NULL AND emotion IS NOT NULL"
        )
      )
    end

    for target <- [:post, :blog, :changelog, :doc, :comment] do
      alter table(:"#{target}_reaction_infos", prefix: "cms") do
        add(:upvote_preview_revision, :bigint, default: 0, null: false)

        if target != :comment do
          add(:collect_preview_revision, :bigint, default: 0, null: false)
        end
      end

      alter table(:"#{target}_emotion_infos", prefix: "cms") do
        add(:preview_revision, :bigint, default: 0, null: false)
      end
    end

    # Equality on the target (and emotion) leaves a backwards time/id scan of five facts.
    for {table, scope} <- [
          article_upvotes: [:article_id],
          article_collects: [:article_id],
          articles_users_emotions: [:article_id, :emotion],
          comments_upvotes: [:comment_id],
          comments_users_emotions: [:comment_id, :emotion]
        ] do
      create(
        index(table, scope ++ [:inserted_at, :id],
          prefix: "cms",
          name: :"#{table}_member_preview_index"
        )
      )
    end
  end
end
