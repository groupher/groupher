defmodule GroupherServer.EventHub.Model.Retirement do
  @moduledoc """
  来源删除后保留稳定身份摘要，不保存事实正文或目标内容。

      事件 ID -> 事件类型和业务键摘要 -> 拒绝重提
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.default()
  @primary_key {:event_id, Ecto.UUID, autogenerate: false}

  schema "event_hub_retirements" do
    field(:event_type, :string)
    field(:key_digest, :binary)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
