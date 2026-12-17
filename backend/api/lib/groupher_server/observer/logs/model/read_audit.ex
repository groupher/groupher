defmodule GroupherServer.Observer.Logs.Model.ReadAudit do
  @moduledoc """
  保存社区日志读取的操作者、动作和经过裁剪的条件。

      Logger 查询 -> ReadAudit -> 独立保留清理
  """
  use Ecto.Schema

  @primary_key {:event_id, Ecto.UUID, autogenerate: true}
  @schema_prefix Helper.Constant.DBPrefix.observer()
  schema "diagnostic_read_audits" do
    field(:environment, :string)
    field(:community_id, :integer)
    field(:actor_id, :integer)
    field(:action, :string)
    field(:outcome, :string)
    field(:filter, :map, default: %{})
    field(:occurred_at, :utc_datetime)
  end
end
