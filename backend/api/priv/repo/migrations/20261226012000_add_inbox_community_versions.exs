defmodule GroupherServer.Repo.Migrations.AddInboxCommunityVersions do
  @moduledoc "为隔离收件箱扫描保留已核验的社区生命周期版本。"
  use Ecto.Migration

  def change do
    alter table(:inbox_scans, prefix: "messaging") do
      add(:community_versions, :map)
    end
  end
end
