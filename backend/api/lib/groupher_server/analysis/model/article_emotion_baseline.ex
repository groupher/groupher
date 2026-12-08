defmodule GroupherServer.Analysis.Model.ArticleEmotionBaseline do
  @moduledoc """
  标记启用小时快照前就已存在的文章，并保存首次可证明的各类表情数。

      迁移登记文章 -> 后台首次观测 -> 按实际观测时间参与历史查询
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  @primary_key {:article_id, Ecto.UUID, autogenerate: false}
  schema "article_emotion_baselines" do
    field(:article_type, Ecto.Enum, values: GroupherServer.CMS.artiment_threads_article_enums())
    field(:observed_at, :utc_datetime)
    field(:interaction_revision, :integer)
    field(:totals, :map)
  end
end
