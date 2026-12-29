defmodule GroupherServer.Repo.Migrations.RenameAccountsSchema do
  @moduledoc """
  Moves Accounts to its canonical namespace without replacing relations or guards.
  """
  use Ecto.Migration

  def up do
    execute("ALTER SCHEMA account RENAME TO accounts")
    update_deletion_guard("accounts", "TG_TABLE_SCHEMA")
  end

  def down do
    execute("ALTER SCHEMA accounts RENAME TO account")
    update_deletion_guard("account", "'account'")
  end

  defp update_deletion_guard(prefix, schema) do
    execute("""
    CREATE OR REPLACE FUNCTION #{prefix}.guard_users_physical_deletion() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      RAISE EXCEPTION USING
        ERRCODE = '23514',
        CONSTRAINT = 'account_users_physical_delete_forbidden',
        SCHEMA = #{schema},
        TABLE = 'users',
        MESSAGE = 'Physical account deletion is disabled';
    END;
    $$;
    """)
  end
end
