defmodule InteractionA0.PriorState do
  @moduledoc """
  只准备隔离实验的既有身份映射与空投影，不改测量中的业务写入。

      一次真实加撤建立目标模板 -> 为测试账号建立同形身份映射 -> 真实 GraphQL 测量
  """
  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Analysis.Model.ArticleParticipant

  def template(article, actor) do
    with {:ok, _} <- CMS.Interactions.upvote(article, actor, Ecto.UUID.generate()),
         {:ok, _} <- CMS.Interactions.undo_upvote(article, actor, Ecto.UUID.generate()) do
      participant = Repo.get_by!(ArticleParticipant, article_id: article.id, user_id: actor.id)
      {:ok, %{counted: participant.counted, detached_at: participant.detached_at}}
    end
  end

  def seed_member(article, actor, template) do
    row = %{
      id: Ecto.UUID.generate(),
      listing_ref: Ecto.UUID.generate(),
      article_id: article.id,
      user_id: actor.id,
      counted: template.counted,
      detached_at: template.detached_at
    }

    case Repo.insert_all(ArticleParticipant, [row],
           on_conflict: :nothing,
           conflict_target: [:article_id, :user_id]
         ) do
      {n, _} when n in [0, 1] -> {:ok, n}
    end
  end
end
