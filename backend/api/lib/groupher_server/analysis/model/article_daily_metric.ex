defmodule GroupherServer.Analysis.Model.ArticleDailyMetric do
  @moduledoc """
  按 UTC 日保存保留窗口外的小时动作合计。

      小时清理 -> 日归档 -> Article Insights 趋势
  """

  use Ecto.Schema

  alias GroupherServer.Analysis
  alias Analysis.Const
  alias Helper.Constant.DBPrefix

  @schema_prefix DBPrefix.cms()

  schema "article_daily_metrics" do
    field(:community_id, :id)
    field(:binding_id, :id)
    field(:article_type, Ecto.Enum, values: GroupherServer.CMS.artiment_threads_article_enums())
    field(:article_id, Ecto.UUID)
    field(:bucket_started_at, :utc_datetime)
    field(:metric, Ecto.Enum, values: Const.metrics())
    field(:actor_type, Ecto.Enum, values: Const.actor_dimensions())
    field(:is_authenticated, :boolean, default: false)
    field(:policy_version, :integer, default: 0)
    field(:emotion, :string, default: "")
    field(:value, :integer, default: 0)

    timestamps(type: :utc_datetime)
  end
end
