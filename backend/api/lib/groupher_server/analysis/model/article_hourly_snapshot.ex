defmodule GroupherServer.Analysis.Model.ArticleHourlySnapshot do
  @moduledoc """
  Analysis 消费原始互动事件后保存的 UTC 小时末值。保留切换前已登记的候选及待办。

      已提交的原始事件 -> Analysis 聚合事务 -> 小时趋势
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  schema "article_hourly_snapshots" do
    field(:article_id, Ecto.UUID)
    field(:article_type, Ecto.Enum, values: GroupherServer.CMS.artiment_threads_article_enums())
    field(:metric, :string)
    field(:bucket_started_at, :utc_datetime)
    field(:pending_count, :integer)
    field(:candidate_revision, :integer)
    field(:candidate_total, :integer)
    field(:conflict, :boolean)
    field(:interaction_revision, :integer)
    field(:total_after, :integer)
  end
end
