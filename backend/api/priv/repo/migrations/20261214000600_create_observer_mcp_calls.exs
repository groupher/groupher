defmodule GroupherServer.Repo.Migrations.CreateObserverMcpCalls do
  use Ecto.Migration

  def change do
    create table(:mcp_calls, prefix: "observer", primary_key: false) do
      add(:call_id, :uuid, primary_key: true)
      add(:request_id, :string, size: 128)
      add(:tool, :string, size: 64, null: false)
      add(:occurred_at, :timestamptz, null: false)
      add(:duration_ms, :integer, null: false)
      add(:result, :string, size: 24, null: false)
      add(:failure_stage, :string, size: 24)
      add(:failure_field, :string, size: 24)
      add(:error_code, :string, size: 64)
      add(:upstream_result, :string, size: 24)
      add(:login, :string, size: 64)
      add(:community_slug, :string, size: 128)
      add(:client, :string, size: 64)
      add(:client_version, :string, size: 32)
      add(:transport, :string, size: 12, null: false)
      add(:summary, :map)
      add(:mcp_release, :string, size: 100)
      add(:api_release, :string, size: 100)

      timestamps(updated_at: false)
    end

    create(index(:mcp_calls, [:occurred_at, :call_id], prefix: "observer"))
    create(index(:mcp_calls, [:tool, :occurred_at, :call_id], prefix: "observer"))
    create(index(:mcp_calls, [:request_id], prefix: "observer", where: "request_id IS NOT NULL"))
    create(index(:mcp_calls, [:inserted_at], prefix: "observer"))

    create(
      constraint(:mcp_calls, :mcp_calls_hosted_transport,
        prefix: "observer",
        check: "transport = 'http'"
      )
    )

    create(
      constraint(:mcp_calls, :mcp_calls_duration_ms_nonnegative,
        prefix: "observer",
        check: "duration_ms >= 0"
      )
    )
  end
end
