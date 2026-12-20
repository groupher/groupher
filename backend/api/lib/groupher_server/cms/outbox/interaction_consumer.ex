defmodule GroupherServer.CMS.Outbox.InteractionConsumer do
  @moduledoc """
  在独立互动连接池中运行有界消费者工作。

      Oban -> InteractionConsumer -> Stats / Preview
  """

  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.{MemberPreviews.AsyncPreview, Projection.AsyncStats, Consumers}

  @doc "运行登记的后台统计或预览角色。"
  def run(role)
      when role in [
             :stats,
             :preview,
             :analysis,
             :ticket,
             :achievement,
             :notification,
             :search,
             :cache
           ] do
    previous = Repo.put_dynamic_repo(GroupherServer.InteractionRepo)

    try do
      case role do
        :stats ->
          AsyncStats.run()

        :preview ->
          AsyncPreview.run()

        downstream ->
          Consumers.run(downstream)
      end
    after
      Repo.put_dynamic_repo(previous)
    end
  end
end
