defmodule GroupherServer.Analysis.Model.InteractionHour do
  @moduledoc """
  按 UTC 小时保存规范文章的动作数量、净变化与维修增量。

      Analysis -> InteractionHour -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "analysis_interaction_hours" do
    field(:article_id, Ecto.UUID)
    field(:type, :string)
    field(:emotion, :string)
    field(:bucket_started_at, :utc_datetime)
    field(:granularity, :string, default: "hour")
    field(:adds, :integer, default: 0)
    field(:removes, :integer, default: 0)
    field(:maintenance_delta, :integer, default: 0)
    field(:net, :integer, default: 0)
    timestamps(type: :utc_datetime)
  end
end
