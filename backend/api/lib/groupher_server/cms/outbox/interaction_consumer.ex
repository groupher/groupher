defmodule GroupherServer.CMS.Outbox.InteractionConsumer do
  @moduledoc """
  在独立互动连接池中运行有界消费者工作。

      Oban -> InteractionConsumer -> Stats / Preview
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.{MemberPreviews, Projection.AsyncStats, Consumers}

  @doc "运行登记的后台角色；统计和预览在有界领取内复用连接，各组仍独立提交。"
  def run(role)
      when role in [
             :stats,
             :preview,
             :analysis,
             :ticket,
             :achievement,
             :notification,
             :search,
             :cache,
             :ticket_repair,
             :retention
           ] do
    previous = Repo.put_dynamic_repo(GroupherServer.InteractionRepo)

    try do
      case role do
        :stats ->
          Repo.checkout(&AsyncStats.run/0)

        :preview ->
          Repo.checkout(&MemberPreviews.run/0)

        :retention ->
          CMS.Outbox.InteractionRetention.prune(DateTime.utc_now(:second), 500)

        downstream ->
          Consumers.run(downstream)
      end
    after
      Repo.put_dynamic_repo(previous)
    end
  end
end
