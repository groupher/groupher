defmodule GroupherServer.CMS.Interactions.Model.CollectCredit do
  @moduledoc """
  记录收藏事实的净奖励状态与首次受益人，允许撤销先于新增消费。

      Fact identity -> CollectCredit -> idempotent account achievement
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  @primary_key {:fact_ref, :string, autogenerate: false}

  schema "interaction_collect_credits" do
    field(:beneficiary_user_ref, :integer)
    field(:credited, :boolean, default: false)
    field(:removed, :boolean, default: false)
    timestamps(type: :utc_datetime)
  end
end
