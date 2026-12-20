defmodule GroupherServer.Monitor.Findings.Model.DetectorState do
  @moduledoc """
  每个环境、范围与检测器独立持久化最近成功窗口。

      Successful detection -> committed state -> stale window check
  """

  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.monitor()

  schema "detector_states" do
    field(:evaluation_status, :string)
    field(:sample_count, :integer)
    field(:attempt_id, Ecto.UUID)
    field(:attempt_sequence, :integer, default: 0)
    field(:attempt_status, :string)
    field(:attempt_version, :integer)
    field(:attempt_from, :utc_datetime)
    field(:attempt_until, :utc_datetime)
    field(:attempt_ingested_before, :utc_datetime)
    field(:attempt_started_at, :utc_datetime)
    field(:attempt_deadline, :utc_datetime)
    field(:attempt_finished_at, :utc_datetime)
    field(:attempt_reason, :string)
    field(:group_state, :map, default: %{})
    field(:group_baseline, :map, default: %{})
    field(:baseline_until, :utc_datetime)
    field(:baseline_version, :integer)
    field(:environment, :string)
    field(:scope_key, :string)
    field(:community_id, :integer)
    field(:detector, :string)
    field(:detector_version, :integer)
    field(:scheduler_until, :utc_datetime)
    field(:completed_from, :utc_datetime)
    field(:completed_until, :utc_datetime)
    field(:completed_ingested_before, :utc_datetime)
    field(:succeeded_at, :utc_datetime)
  end
end
