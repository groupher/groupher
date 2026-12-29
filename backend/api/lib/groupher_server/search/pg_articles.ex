defmodule GroupherServer.Search.PgArticles do
  @moduledoc """
  隔离的文章全文候选。只从当前可用的索引读完整键和选版，内容与统计由 CMS 回读。

      授权组合 -> PG 召回 -> 相关性与完整键 -> 可验证候选
  """

  import Ecto.Query
  alias GroupherServer.{Repo, Search}
  alias Search.Model.Document

  @doc "重建时拒绝普通读取，版本用于游标校验。"
  def version do
    case Search.IndexOwnership.index_version() do
      {:ok, id} -> id
      _ -> nil
    end
  end

  @doc "只接受受控文章作用域，保留原相关性和稳定顺序。"
  def fetch(query, _, position, size) do
    with true <- is_binary(version()),
         true <- Enum.all?(query.scopes, &(&1.selectors.type == :article)),
         {:ok, after_key} <- position_key(position) do
      rows = fetch_articles(query.text, query.scopes, after_key, size)

      candidates =
        for {score, type, thread, id, scope, snapshot} <- rows do
          %{
            key: {type, thread, id, scope},
            revision: snapshot,
            position: [score, Atom.to_string(type), Atom.to_string(thread), id, scope, snapshot]
          }
        end

      {:ok, %{candidates: candidates, exhausted: length(rows) < size}}
    else
      false -> {:error, :source_unavailable}
      error -> error
    end
  end

  defp position_key(nil), do: {:ok, nil}

  defp position_key([score, "article", thread, id, scope, snapshot])
       when score in 0..2 and thread in ["post", "blog", "changelog", "doc"] and
              is_binary(id) and is_integer(scope) and scope > 0 and is_binary(snapshot) do
    {:ok, {score, :article, String.to_existing_atom(thread), id, scope, snapshot}}
  end

  defp position_key(_), do: {:error, :invalid_cursor}

  defp fetch_articles(text, scopes, position, size) do
    pairs =
      Enum.reduce(scopes, dynamic(false), fn scope, acc ->
        dynamic(
          [d],
          ^acc or (d.community_ref == ^scope.community and d.thread == ^scope.selectors.thread)
        )
      end)

    base =
      from(d in Document,
        where: d.state == :active and d.type == :article,
        where: ^pairs,
        select: %{
          type: d.type,
          thread: d.thread,
          resource_id: d.resource_ref,
          binding_id: d.scope_ref,
          revision: d.snapshot_id,
          title: d.title,
          body: d.plain_text
        }
      )

    normalized = text |> String.downcase(:ascii) |> String.split() |> Enum.join(" ")
    fetch_ranked(base, normalized, position, size)
  end

  defp fetch_ranked(base, text, after_key, size) do
    matched = matching(base, text)

    ranked =
      from(d in matched,
        select: %{
          type: d.type,
          thread: d.thread,
          resource_id: d.resource_id,
          binding_id: d.binding_id,
          revision: d.revision,
          score:
            fragment(
              "CASE WHEN ? = ? THEN 2 WHEN strpos(?, ?) > 0 THEN 1 ELSE 0 END",
              d.title,
              ^text,
              d.title,
              ^text
            )
        }
      )

    query =
      from(d in subquery(ranked),
        order_by: [desc: d.score, asc: d.type, asc: d.thread],
        limit: ^size,
        select: {d.score, d.type, d.thread, d.resource_id, d.binding_id, d.revision}
      )

    query |> order_keys() |> after_position(after_key) |> Repo.all()
  end

  defp order_keys(query) do
    order_by(query, [d],
      asc: fragment("? COLLATE \"C\"", d.resource_id),
      asc: d.binding_id
    )
  end

  @doc false
  def matching(base, text) do
    words = text |> String.downcase(:ascii) |> String.split()
    Enum.reduce(words, from(d in subquery(base)), &match_word/2)
  end

  defp match_word(word, query) do
    if Regex.match?(~r/\A[a-z]+\z/, word) do
      where(
        query,
        [d],
        fragment("to_tsvector('english', ?) @@ plainto_tsquery('english', ?)", d.title, ^word) or
          fragment("to_tsvector('english', ?) @@ plainto_tsquery('english', ?)", d.body, ^word)
      )
    else
      where(
        query,
        [d],
        fragment("strpos(?, ?) > 0 OR strpos(?, ?) > 0", d.title, ^word, d.body, ^word)
      )
    end
  end

  defp after_position(query, nil), do: query

  defp after_position(query, {score, type, thread, id, binding, _}) do
    where(
      query,
      [d],
      d.score < ^score or
        (d.score == ^score and
           fragment(
             "ROW(?, ?, ? COLLATE \"C\", ?) > ROW(?, ?, ? COLLATE \"C\", ?)",
             d.type,
             d.thread,
             d.resource_id,
             d.binding_id,
             type(^type, d.type),
             type(^thread, d.thread),
             type(^id, :string),
             type(^binding, d.binding_id)
           ))
    )
  end
end
