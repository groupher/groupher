defmodule GroupherServer.Repo.Migrations.DescribeObserverFindings do
  use Ecto.Migration

  def change do
    alter table(:findings, prefix: "observer") do
      add(:created_at, :timestamptz)
    end

    create(
      index(:findings, [:environment, :scope_key, :source, :created_at, :finding_id],
        prefix: "observer"
      )
    )
  end
end
