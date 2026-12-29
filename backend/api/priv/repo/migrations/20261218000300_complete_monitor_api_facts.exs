defmodule GroupherServer.Repo.Migrations.CompleteMonitorApiFacts do
  use Ecto.Migration

  def change do
    alter table(:api_requests, prefix: "monitor") do
      add(:completed_at, :timestamptz)
      add(:execution_status, :string)
      add(:execution_error_count, :integer)
      add(:execution_error_classes, {:array, :string})
      add(:operation_type, :string)
      add(:root_field_count, :integer)
      add(:access_complete, :boolean)
    end

    alter table(:credential_access_events, prefix: "monitor") do
      add(:stage, :string)
      add(:response_key, :string)
    end

    create(
      constraint(:api_requests, :api_execution_status_valid,
        prefix: "monitor",
        check:
          "execution_status IS NULL OR execution_status IN ('succeeded','partial_failed','failed','not_executed','unknown')"
      )
    )

    create(
      constraint(:api_requests, :api_execution_error_count_valid,
        prefix: "monitor",
        check: "execution_error_count IS NULL OR execution_error_count >= 0"
      )
    )

    create(
      constraint(:api_requests, :api_root_field_count_valid,
        prefix: "monitor",
        check: "root_field_count IS NULL OR root_field_count >= 0"
      )
    )

    create(
      constraint(:credential_access_events, :access_stage_valid,
        prefix: "monitor",
        check:
          "stage IS NULL OR stage IN ('origin_validation','credential_authentication','operation_admission','field_authorization')"
      )
    )
  end
end
