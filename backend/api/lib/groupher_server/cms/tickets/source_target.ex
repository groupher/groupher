defmodule GroupherServer.CMS.Tickets.SourceTarget do
  @moduledoc """
  将工作台的公开链接解析为绑定命令所需的实际资源 ID。
  解析与命令均按本社区核验来源可见性。

      Public source path -> Community Gate -> stable Article or Comment identity
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Gate.Context.Scope
  alias CMS.Model.{Article, Comment, TicketState}

  def resolve(community, %{parent_thread: :ticket, parent_number: number} = path)
      when is_integer(number) and number > 0 do
    with nil <- path[:comment_number],
         {:ok, scope} <- CMS.Gate.scope(TicketState, nil, :read, Scope.Ticket.public(community)) do
      from([ticket_state: t, ticket_binding: b] in scope,
        where: b.inner_id == ^number,
        select: t.article_id
      )
      |> source_id()
    else
      _ -> {:error, CMS.Tickets.ErrorCat.not_found()}
    end
  end

  def resolve(community, %{parent_thread: thread, parent_number: number} = path)
      when thread in [:post, :blog, :changelog, :doc] and is_integer(number) and number > 0 do
    context = if thread == :doc, do: Scope.Doc.public(), else: Scope.Article.public(thread)
    scope = CMS.Gate.scope(Article, nil, :read, context)

    parent =
      from([a, gate_community: c, gate_article_binding: b] in scope,
        where: c.id == ^community.id and b.inner_id == ^number,
        select: a.id
      )

    case path[:comment_number] do
      nil ->
        source_id(parent)

      n when is_integer(n) and n > 0 ->
        visible =
          CMS.Gate.scope(
            Comment,
            nil,
            :read,
            Scope.Comment.for_thread(thread, community_id: community.id)
          )

        from([c, gate_comment_lifecycle: l] in visible,
          where: l.state == :visible and c.article_id in subquery(parent) and c.inner_id == ^n,
          select: c.id
        )
        |> source_id()

      _ ->
        {:error, CMS.Tickets.ErrorCat.not_found()}
    end
  end

  def resolve(_, _), do: {:error, CMS.Tickets.ErrorCat.not_found()}

  defp source_id(query) do
    case Repo.one(query) do
      nil -> {:error, CMS.Tickets.ErrorCat.not_found()}
      id -> {:ok, id}
    end
  end
end
