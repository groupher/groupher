defmodule GroupherServer.Repo.Migrations.DropLegacyCredentialTables do
  use Ecto.Migration

  # Legacy tables are dropped atomically by CreateCredentials; kept as a no-op
  # so existing migration history remains forward-only.
  def change, do: :ok
end
