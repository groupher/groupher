defmodule GroupherServer.Observer.Findings.Model.DetectorState do
  @moduledoc """
  每个环境、范围与检测器独立持久化最近成功窗口。

      Successful detection -> committed state -> stale window check
  """

  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.observer()

  schema "detector_states" do
    field(:environment, :string)
    field(:scope_key, :string)
    field(:community_id, :integer)
    field(:detector, :string)
    field(:detector_version, :integer)
    field(:completed_until, :utc_datetime)
    field(:completed_ingested_before, :utc_datetime)
    field(:succeeded_at, :utc_datetime)
  end
end
