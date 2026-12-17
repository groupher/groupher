defmodule GroupherServer.Observer.Findings.Model.Disposition do
  @moduledoc """
  保留已授权管理者对发现作出的处置，供内部复核原版本与时间。

      管理操作 -> 发现状态事务 -> 处置历史
  """

  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.observer()
  @primary_key false

  schema "finding_dispositions" do
    field(:finding_id, Ecto.UUID, primary_key: true)
    field(:status_version, :integer, primary_key: true)
    field(:status, :string)
    field(:actor_id, :integer)
    field(:release, :string)
    field(:occurred_at, :utc_datetime)
    field(:evidence_snapshot, :map)
  end
end
