defmodule GroupherServer.Analysis.Model.ArticleParticipant do
  @moduledoc """
  保存本篇文章内的随机统计标识与可解除的账号映射。

      互动事件 -> 小时聚合 -> 人数与名单查询
  """
  use Ecto.Schema
  alias Helper.Constant.DBPrefix
  @schema_prefix DBPrefix.cms()
  use Flop.Schema
  @flop_options [sortable: [:listing_ref], filterable: []]
  @primary_key {:id, Ecto.UUID, autogenerate: true}
  schema "article_participants" do
    field(:article_id, Ecto.UUID)
    field(:user_id, :integer)
    field(:listing_ref, Ecto.UUID)
    field(:counted, :boolean)
    field(:detached_at, :utc_datetime)
  end
end
