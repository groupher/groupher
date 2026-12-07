defmodule GroupherServer.CMS.Tickets.InteractionSources do
  @moduledoc """
  Resolves the shared Ticket worker key to the article or comment that owns the
  interaction. Commands register keys in the transaction that creates a link.

      Ticket source link -> shared worker key -> canonical Article or Comment
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.{Article, Comment}
  alias CMS.Tickets.Model.InteractionSource

  def register(:comment, comment_id) when is_integer(comment_id) do
    Repo.insert_all(InteractionSource, [%{id: Ecto.UUID.generate(), comment_id: comment_id}],
      conflict_target: [:comment_id],
      on_conflict: :nothing
    )

    {:ok,
     Repo.one!(from(s in InteractionSource, where: s.comment_id == ^comment_id, select: s.id))}
  end

  def register(thread, id) when thread in [:post, :blog, :doc, :changelog, :ticket] do
    Repo.insert_all(InteractionSource, [%{id: id, article_id: id}], on_conflict: :nothing)
    {:ok, id}
  end

  def target(key) do
    query =
      from(s in InteractionSource,
        left_join: a in Article,
        on: a.id == s.article_id,
        left_join: c in Comment,
        on: c.id == s.comment_id,
        where: s.id == ^key,
        select: {s.article_id, a.thread, s.comment_id, c.thread}
      )

    case Repo.one(query) do
      {id, thread, nil, nil} ->
        {:ok, {:article, thread, id}}

      {nil, nil, id, thread} ->
        {:ok, {:comment, thread, id}}

      nil ->
        # Direct Article UUIDs resolve before the worker has seen the first link.
        case Repo.one(from(a in Article, where: a.id == ^key, select: a.thread)) do
          nil -> {:error, CMS.Tickets.ErrorCat.not_found()}
          thread -> {:ok, {:article, thread, key}}
        end
    end
  end
end
