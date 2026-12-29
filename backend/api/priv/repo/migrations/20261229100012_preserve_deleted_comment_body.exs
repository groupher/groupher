defmodule GroupherServer.Repo.Migrations.PreserveDeletedCommentBody do
  use Ecto.Migration

  def change do
    alter table(:comment_bodies, prefix: "cms") do
      add(:body_before_deletion, :map)
    end
  end
end
