defmodule GroupherServer.Repo.Migrations.RemoveApiTokenQuota do
  use Ecto.Migration

  def change do
    alter table(:api_tokens, prefix: "account") do
      remove(:request_window, :bigint)
      remove(:request_count, :integer, default: 0, null: false)
    end
  end
end
