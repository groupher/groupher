defmodule GroupherServer.Analysis.Model.ArticleParticipationSummary do
  @moduledoc """
  保存公开的累计互动人数及可靠覆盖起点。

      互动事件 -> 小时聚合 -> 人数与名单查询
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  @primary_key {:article_id, Ecto.UUID, autogenerate: false}
  schema "article_participation_summaries" do
    field(:count, :integer)
    field(:coverage_from, :utc_datetime)
  end
end
