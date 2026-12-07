defmodule GroupherServer.Repo.Migrations.RenameOutboxRetryInitiatorType do
  use Ecto.Migration

  def change do
    rename(table(:outbox_retries, prefix: "cms"), :initiator_kind, to: :initiator_type)
  end
end
