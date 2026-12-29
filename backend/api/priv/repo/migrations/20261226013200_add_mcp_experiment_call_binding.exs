defmodule GroupherServer.Repo.Migrations.AddMcpExperimentCallBinding do
  use Ecto.Migration

  def change do
    alter table(:mcp_calls, prefix: "monitor") do
      add(:entry_tool, :string)
      add(:operation, :string)
      add(:exposure, :string)
    end
  end
end
