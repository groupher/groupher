defmodule GroupherServer.Analysis.Model.ArticleParticipationFact do
  @moduledoc """
  记录与一次具体业务事实的对应关系，供读取时重新判断身份可见性。

      互动事件 -> 小时聚合 -> 人数与名单查询
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  schema "article_participation_facts" do
    field(:article_id, Ecto.UUID)
    field(:binding_id, :integer)
    field(:hour, :utc_datetime)
    field(:method, Ecto.Enum, values: [:upvote, :emotion, :comment])
    field(:emotion, :string)
    field(:participant_key, Ecto.UUID)
    field(:fact_id, :integer)
  end
end
