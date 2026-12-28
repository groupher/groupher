defmodule GroupherServer.Search.PgComments do
  @moduledoc """
  按当前索引代召回评论完整键和正文版本。

      受控社区与线程 -> PostgreSQL 全文候选 -> 稳定键与正文版本
  """

  import Ecto.Query
  alias GroupherServer.{Repo, Search}
  alias Search.Model.Document

  @doc "返回当前可读重建代，重建时关闭候选读取。"
  def version do
    case Search.IndexOwnership.index_version() do
      {:ok, id} -> id
      _ -> nil
    end
  end

  @doc "只从已发现的评论作用域召回，正文留给 CMS 当前权限确认。"
  def fetch(query, _, position, size) do
    with true <- is_binary(version()),
         true <- Enum.all?(query.scopes, &(&1.selectors.type == :comment)),
         {:ok, after_key} <- position_key(position) do
      rows =
        query.scopes
        |> scoped()
        |> matching(query.text)
        |> after_position(after_key)
        |> limit(^size)
        |> Repo.all()

      candidates =
        for {thread, id, scope, version, hash} <- rows do
          %{
            key: {:comment, thread, id, scope},
            revision: {version, hash},
            position: [Atom.to_string(thread), id, scope]
          }
        end

      {:ok, %{candidates: candidates, exhausted: length(rows) < size}}
    else
      false -> {:error, :source_unavailable}
      error -> error
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :source_unavailable}
  end

  defp scoped(scopes) do
    pairs =
      Enum.reduce(scopes, dynamic(false), fn scope, previous ->
        dynamic(
          [d],
          ^previous or
            (d.community_ref == ^scope.community and d.thread == ^scope.selectors.thread)
        )
      end)

    from(d in Document,
      where: d.type == :comment and d.state == :active,
      where: ^pairs,
      order_by: [
        asc: d.thread,
        asc: fragment("? COLLATE \"C\"", d.resource_ref),
        asc: d.scope_ref
      ],
      select: {d.thread, d.resource_ref, d.scope_ref, d.body_version, d.body_hash}
    )
  end

  defp matching(query, text) do
    words = text |> String.downcase(:ascii) |> String.split()

    Enum.reduce(words, query, fn word, source ->
      if Regex.match?(~r/\A[a-z]+\z/, word) do
        where(
          source,
          [d],
          fragment(
            "to_tsvector('english', ?) @@ plainto_tsquery('english', ?)",
            d.plain_text,
            ^word
          )
        )
      else
        where(source, [d], fragment("strpos(?, ?) > 0", d.plain_text, ^word))
      end
    end)
  end

  defp position_key(nil), do: {:ok, nil}

  defp position_key([thread, id, scope])
       when thread in ["post", "blog", "changelog", "doc"] and is_binary(id) and
              is_integer(scope) and scope > 0 do
    {:ok, {String.to_existing_atom(thread), id, scope}}
  end

  defp position_key(_), do: {:error, :invalid_cursor}

  defp after_position(query, nil), do: query

  defp after_position(query, {thread, id, scope}) do
    where(
      query,
      [d],
      fragment(
        "ROW(?, ? COLLATE \"C\", ?) > ROW(?, ? COLLATE \"C\", ?)",
        d.thread,
        d.resource_ref,
        d.scope_ref,
        type(^thread, d.thread),
        type(^id, :string),
        type(^scope, d.scope_ref)
      )
    )
  end
end
