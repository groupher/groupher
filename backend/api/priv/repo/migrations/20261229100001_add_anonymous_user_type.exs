defmodule GroupherServer.Repo.Migrations.AddAnonymousUserType do
  use Ecto.Migration

  def change do
    alter table(:users, prefix: "accounts") do
      add(:type, :string, null: false, default: "registered")
    end

    create(
      constraint(:users, :users_type_check,
        prefix: "accounts",
        check: "type IN ('registered','anonymous')"
      )
    )
  end
end
