defmodule GroupherServer.Repo.Migrations.DropRedundantCredentialIndexes do
  use Ecto.Migration

  @indexes ~w(
    credentials_type_inserted_at_index
    credentials_user_id_inserted_at_index
    credentials_issuer_id_inserted_at_index
    credentials_type_id_index
    credentials_user_id_id_index
    credentials_issuer_id_id_index
  )

  def up do
    for name <- @indexes do
      execute("DROP INDEX IF EXISTS account.#{name}")
    end
  end

  def down, do: raise("forward-only migration")
end
