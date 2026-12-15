defmodule GroupherServer.Repo.Migrations.CreateObserverMcpFeedback do
  use Ecto.Migration

  def change do
    alter table(:mcp_calls, prefix: "observer") do
      add(:intent, :string, size: 16)
      add(:feedback_subject, :string, size: 64)
    end

    create table(:mcp_feedbacks, prefix: "observer", primary_key: false) do
      add(
        :call_id,
        references(:mcp_calls,
          prefix: "observer",
          column: :call_id,
          type: :uuid,
          on_delete: :delete_all
        ),
        primary_key: true
      )

      add(:category, :string, size: 32, primary_key: true)
      add(:inserted_at, :timestamptz, null: false)
    end

    create(index(:mcp_feedbacks, [:inserted_at, :call_id], prefix: "observer"))

    create table(:mcp_feedback_quotas, prefix: "observer", primary_key: false) do
      add(:subject, :string, size: 64, primary_key: true)
      add(:window_start, :timestamptz, null: false)
      add(:used, :integer, null: false)
    end

    create(index(:mcp_feedback_quotas, [:window_start], prefix: "observer"))
  end
end
