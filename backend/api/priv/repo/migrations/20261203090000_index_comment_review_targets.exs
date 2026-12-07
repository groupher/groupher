defmodule GroupherServer.Repo.Migrations.IndexCommentReviewTargets do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create(
      index(:artiment_reviews, [:comment_id],
        prefix: "cms",
        where: "comment_id IS NOT NULL",
        concurrently: true
      )
    )
  end
end
