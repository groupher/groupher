defmodule GroupherServer.Repo.Migrations.GuardDetachedInteractionIdentity do
  @moduledoc false
  use Ecto.Migration

  def change do
    alter table(:users, prefix: "accounts") do
      add(:interaction_detached_at, :timestamptz)
    end
  end
end
