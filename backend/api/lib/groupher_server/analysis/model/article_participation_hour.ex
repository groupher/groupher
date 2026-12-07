defmodule GroupherServer.Analysis.Model.ArticleParticipationHour do
  @moduledoc """
  每个文章、绑定、小时、互动方式、表情及账号组合只保留一条历史参与关系。

      互动事件 -> 小时聚合 -> 人数与名单查询
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  schema "article_participation_hours" do
    field(:article_id, Ecto.UUID)
    field(:binding_id, :integer)
    field(:hour, :utc_datetime)
    field(:method, Ecto.Enum, values: [:upvote, :emotion, :comment])
    field(:emotion, :string)
    field(:participant_key, Ecto.UUID)
  end
end
