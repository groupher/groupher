defmodule GroupherServer.CMS.Outbox.InteractionRoutes do
  @moduledoc """
  按原变化与同批 Ticket 来源决定精确待办；统计和预览的合并进度由交接方维护。

      InteractionEvent -> Ticket 来源集合 -> 消费者
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Interactions.InboxOrigin

  @doc "只对非 Post 文章的点赞和表情批量查询已登记的 Ticket 来源。"
  def ticket_sources(events) do
    ids =
      for event <- events,
          event.target_type == :article and event.article_thread != "post" and
            event.type in [:upvote, :emotion],
          do: event.article_ref

    case ids do
      [] ->
        MapSet.new()

      _ ->
        Repo.all(
          from(s in CMS.Tickets.Model.InteractionSource,
            where: s.article_id in ^Enum.uniq(ids),
            select: s.article_id
          )
        )
        |> MapSet.new()
    end
  end

  @doc "按目标、互动和动作确定精确待办角色。"
  def consumers(
        %{
          target_type: :article,
          type: :upvote,
          action: action
        } = event,
        ticket_sources
      ) do
    roles = article_feedback_roles(event, ticket_sources)
    roles = if action == :add, do: ["achievement" | roles], else: roles
    roles = if action == :add or InboxOrigin.enabled?(), do: ["notification" | roles], else: roles
    {:ok, roles}
  end

  def consumers(%{target_type: :article, type: :emotion} = event, ticket_sources) do
    {:ok, article_feedback_roles(event, ticket_sources)}
  end

  def consumers(%{target_type: :article, type: :collect}, _ticket_sources) do
    {:ok, ["stats", "analysis", "achievement", "notification"]}
  end

  def consumers(
        %{target_type: :comment, type: type, action: action},
        _ticket_sources
      )
      when type in [:upvote, :emotion] do
    notify? = type == :upvote and (action == :add or InboxOrigin.enabled?())
    {:ok, if(notify?, do: ["stats", "ticket", "notification"], else: ["stats", "ticket"])}
  end

  def consumers(event, _ticket_sources) do
    {:error, {:unsupported_interaction_source, event.id}}
  end

  defp article_feedback_roles(event, ticket_sources) do
    if event.article_thread == "post" or MapSet.member?(ticket_sources, event.article_ref) do
      ["ticket", "stats", "analysis"]
    else
      ["stats", "analysis"]
    end
  end
end
