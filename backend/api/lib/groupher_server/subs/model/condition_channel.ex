defmodule GroupherServer.Subs.Model.ConditionChannel do
  @moduledoc """
  选项的独立渠道代次和当前起点。

      条件 -> ConditionChannel -> 渠道代次和起点
  """

  use Ecto.Schema

  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.subs()
  @primary_key false

  schema "condition_channels" do
    field(:condition_id, :integer, primary_key: true)
    field(:channel_type, Ecto.Enum, values: [:inbox, :email], primary_key: true)
    field(:generation, :integer)
    field(:enabled_from_boundary, :integer)
  end
end
