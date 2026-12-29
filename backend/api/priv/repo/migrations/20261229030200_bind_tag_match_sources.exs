defmodule GroupherServer.Repo.Migrations.BindTagMatchSources do
  use Ecto.Migration

  def change do
    alter table(:binding_instances, prefix: "cms") do
      add(:tag_revision, :bigint)
    end

    alter table(:binding_match_facts, prefix: "cms") do
      add(:event_id, :uuid)
      add(:actor_id, :bigint)
      add(:rule_boundary, :bigint)
      add(:post_generation, :bigint)
      add(:private_boundary, :bigint)
    end

    create(unique_index(:binding_match_facts, [:event_id], prefix: "cms"))
  end
end
