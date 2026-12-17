defmodule GroupherServer.Repo.Migrations.CreateMcpQuotaBuckets do
  use Ecto.Migration

  def change do
    create table(:mcp_quota_buckets, prefix: "account", primary_key: false) do
      add(:bucket_kind, :string, primary_key: true)
      add(:bucket_id, :bigint, primary_key: true)
      add(:observed_second, :bigint, null: false)
      add(:used, :bigint, null: false)
    end

    create(index(:mcp_quota_buckets, [:observed_second], prefix: "account"))
  end
end
