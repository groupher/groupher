defmodule GroupherServer.Analysis.Model.InteractionProgress do
  @moduledoc """
  保存已发布范围、计算目标和迟到修正进度。

      Analysis -> InteractionProgress -> PostgreSQL
  """

  use Ecto.Schema
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "analysis_interaction_progress" do
    field(:article_id, Ecto.UUID)
    field(:type, :string)
    field(:emotion, :string)
    field(:published_until, :utc_datetime)
    field(:retained_from, :utc_datetime)
    field(:calculating_until, :utc_datetime)
    field(:dirty_from, :utc_datetime)
    field(:generation, :integer, default: 0)
    field(:cursor_at, :utc_datetime)
    field(:failure_reason, :string)
    timestamps(type: :utc_datetime)
  end
end
