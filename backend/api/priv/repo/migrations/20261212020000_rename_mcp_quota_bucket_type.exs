defmodule GroupherServer.Repo.Migrations.RenameMcpQuotaBucketType do
  use Ecto.Migration

  def change do
    rename(table(:mcp_quota_buckets, prefix: "account"), :bucket_kind, to: :bucket_type)
  end
end
