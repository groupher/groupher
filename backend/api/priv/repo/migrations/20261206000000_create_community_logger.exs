defmodule GroupherServer.Repo.Migrations.CreateCommunityLogger do
  use Ecto.Migration

  def change do
    create table(:logger_events, primary_key: false, prefix: "cms") do
      add(:event_id, :uuid, primary_key: true)

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:occurred_at, :timestamptz, null: false)
      add(:component, :string, null: false)
      add(:event, :string, null: false)
      add(:level, :string, null: false)
      add(:outcome, :string, null: false)
      add(:http_request_id, :string)
      add(:initiator_key, :string)
      add(:command_id, :uuid)
      add(:operation_ref, :uuid)
      add(:job_id, :bigint)
      add(:attempt, :integer)
      add(:phase, :string)
      add(:duration_ms, :bigint)
      add(:error_code, :string)
      timestamps()
    end

    create(index(:logger_events, [:community_id, :occurred_at, :event_id], prefix: "cms"))

    for field <- [:http_request_id, :initiator_key, :operation_ref] do
      create(
        index(:logger_events, [:community_id, field, :occurred_at, :event_id],
          prefix: "cms",
          where: "#{field} IS NOT NULL"
        )
      )
    end

    create(index(:logger_events, [:community_id, :job_id, :attempt], prefix: "cms"))

    create table(:logger_inputs, prefix: "cms") do
      add(
        :event_id,
        references(:logger_events,
          column: :event_id,
          type: :uuid,
          prefix: "cms",
          on_delete: :delete_all
        ), null: false)

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:change_id, :bigint, null: false)
      add(:ticket_id, :uuid, null: false)
      add(:operation_ref, :uuid)
      add(:initiator_key, :string)
    end

    create(unique_index(:logger_inputs, [:event_id, :change_id, :ticket_id], prefix: "cms"))
    create(index(:logger_inputs, [:community_id, :ticket_id, :event_id], prefix: "cms"))
    create(index(:logger_inputs, [:community_id, :operation_ref, :event_id], prefix: "cms"))
    create(index(:logger_inputs, [:community_id, :initiator_key, :event_id], prefix: "cms"))

    create table(:logger_read_audits, primary_key: false, prefix: "cms") do
      add(:event_id, :uuid, primary_key: true)

      add(:community_id, references(:communities, prefix: "cms", on_delete: :delete_all),
        null: false
      )

      add(:actor_id, :bigint, null: false)
      add(:action, :string, null: false)
      add(:outcome, :string, null: false)
      add(:filter, :map, null: false, default: %{})
      add(:occurred_at, :timestamptz, null: false)
    end

    create(index(:logger_read_audits, [:occurred_at, :event_id], prefix: "cms"))
    create(index(:logger_events, [:occurred_at, :event_id], prefix: "cms"))
  end
end
