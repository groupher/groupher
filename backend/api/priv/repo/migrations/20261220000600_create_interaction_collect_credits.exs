defmodule GroupherServer.Repo.Migrations.CreateInteractionCollectCredits do
  use Ecto.Migration

  def change do
    create table(:interaction_collect_credits, prefix: "cms", primary_key: false) do
      add(:fact_ref, :text, primary_key: true)
      add(:beneficiary_user_ref, :bigint)
      add(:credited, :boolean, null: false, default: false)
      add(:removed, :boolean, null: false, default: false)
      timestamps()
    end

    create(index(:interaction_events, [:fact_ref, :action], prefix: "cms"))
    create(index(:interaction_collect_credits, [:beneficiary_user_ref], prefix: "cms"))
  end
end
