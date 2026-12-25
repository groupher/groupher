defmodule GroupherServer.Analysis.Model.InteractionCheckpoint do
  @moduledoc """
  保存累计总量的有效截止点及计算代次。

      Analysis -> InteractionCheckpoint -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "analysis_interaction_checkpoints" do
    field(:article_id, Ecto.UUID)
    field(:type, :string)
    field(:emotion, :string)
    field(:cutoff_at, :utc_datetime)
    field(:total, :integer)
    field(:generation, :integer)
    timestamps(type: :utc_datetime)
  end
end
