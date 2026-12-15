defmodule GroupherServer.Observer.Diagnostics.Model.Input do
  @moduledoc """
  保存尝试实际领取的输入及其登记的 Ticket，供用户和资源联合筛选。

      已领取 change -> Input -> 用户 / Ticket 筛选
  """
  use Ecto.Schema

  @schema_prefix Helper.Constant.DBPrefix.observer()
  schema "ticket_projection_inputs" do
    field(:event_id, Ecto.UUID)
    field(:community_id, :integer)
    field(:change_id, :integer)
    field(:ticket_id, Ecto.UUID)
    field(:operation_ref, Ecto.UUID)
    field(:initiator_key, :string)
  end
end
