defmodule GroupherServer.Repo.Migrations.MonitorDetectorValidity do
  use Ecto.Migration

  def change do
    alter table(:detector_states, prefix: "monitor") do
      add(:evaluation_status, :string)
      add(:sample_count, :bigint)
    end

    create(
      constraint(:detector_states, :detector_evaluation_status_valid,
        prefix: "monitor",
        check:
          "evaluation_status IS NULL OR evaluation_status IN ('valid','insufficient','unavailable')"
      )
    )

    create(
      constraint(:detector_states, :detector_sample_count_valid,
        prefix: "monitor",
        check: "sample_count IS NULL OR sample_count >= 0"
      )
    )
  end
end
