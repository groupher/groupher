defmodule GroupherServer.Repo.Migrations.TagObserverRawEnvironment do
  use Ecto.Migration

  @tables [:diagnostic_events, :mcp_calls, :credential_access_events]

  def change do
    for name <- @tables do
      alter table(name, prefix: "observer") do
        add(:environment, :string)
      end
    end
  end
end
