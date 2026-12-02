defmodule GroupherServer.Repo.Migrations.MoveApiTokensToAccount do
  use Ecto.Migration

  def up, do: execute("ALTER TABLE cms.api_tokens SET SCHEMA account")
  def down, do: execute("ALTER TABLE account.api_tokens SET SCHEMA cms")
end
