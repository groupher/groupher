defmodule GroupherServer.Repo.Migrations.MoveGlobalPassportsToPassport do
  use Ecto.Migration

  def up do
    execute("CREATE SCHEMA passport")
    execute("ALTER TABLE cms.global_passports SET SCHEMA passport")
  end

  def down do
    execute("ALTER TABLE passport.global_passports SET SCHEMA cms")
    execute("DROP SCHEMA passport")
  end
end
