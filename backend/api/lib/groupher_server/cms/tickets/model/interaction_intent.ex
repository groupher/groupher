defmodule GroupherServer.CMS.Tickets.Model.InteractionIntent do
  @moduledoc """
  `failed` 标记上次自动处理已失败，用于读取端显示 unavailable；它不禁止后续
  唤醒或 rebuild 重新处理。成功确认会删除意图。

  与业务事实在同一事务中保存的投影更新意图。user_id 为空表示重新核对整个来源。

      事实事务 -> 持久化意图 -> 来源重新核对
  """
  use Ecto.Schema

  @schema_prefix "cms"
  schema "ticket_interaction_intents" do
    field(:community_id, :integer)
    field(:post_id, Ecto.UUID)
    field(:user_id, :integer)
    field(:operation_ref, Ecto.UUID)
    field(:initiator_key, :string)
    field(:ticket_ids, {:array, Ecto.UUID})
    field(:failed, :boolean)
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
