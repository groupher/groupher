defmodule SearchS1.Migration do
  use Ecto.Migration

  def change do
    create table(:search_s1_documents, primary_key: false) do
      add(:type, :text, null: false)
      add(:thread, :text, null: false)
      add(:resource_id, :bigint, null: false)
      add(:binding_id, :bigint, null: false)
      add(:community, :text, null: false)
      add(:revision, :bigint, null: false)
      add(:deleted, :boolean, null: false)
      add(:title, :text, null: false)
      add(:body, :text, null: false)
    end

    create(unique_index(:search_s1_documents, [:type, :thread, :resource_id, :binding_id]))
    create(index(:search_s1_documents, [:community, :deleted]))
  end
end

defmodule SearchS1.Engine do
  @moduledoc """
  独立 PG 基础查询。候选按精确标题、标题命中与完整键排序。

      规范化文本 -> 逐词 AND -> 稳定候选 -> 有界确认
  """

  import Ecto.Query
  alias GroupherServer.{Repo, Search}
  alias Search.Model.Document

  @table "search_s1_documents"

  @doc "同一规范化规则用于写入语料与检索文本。"
  def normalize(text) do
    text |> String.downcase(:ascii) |> String.split() |> Enum.join(" ")
  end

  @doc "只在隔离夹具内执行全量装载。"
  def rebuild(documents) do
    Repo.transact_result(fn ->
      Repo.delete_all(@table)

      count =
        documents
        |> Enum.chunk_every(500)
        |> Enum.sum_by(fn batch ->
          entries = Enum.map(batch, &%{&1 | title: normalize(&1.title), body: normalize(&1.body)})
          {count, _} = Repo.insert_all(@table, entries)
          count
        end)

      {:ok, count}
    end)
  end

  @doc "用户只取 login、nickname 的字面中段，独立于内容查询。"
  def users(text) do
    word = normalize(text)

    from(d in @table,
      where: d.type == "user" and not d.deleted,
      where: fragment("strpos(?, ?) > 0 OR strpos(?, ?) > 0", d.title, ^word, d.body, ^word),
      order_by: [desc: d.resource_id],
      limit: 5,
      select: d.resource_id
    )
    |> Repo.all()
  end

  @doc "逐词匹配，ASCII 英文单词用 PostgreSQL 英文 FTS，混合词和中文用字面子串。"
  def fetch(text, communities, after_key, size) do
    text = normalize(text)

    base =
      from(d in @table,
        where: d.type in ["article", "comment"] and not d.deleted and d.community in ^communities,
        select: %{
          type: d.type,
          thread: d.thread,
          resource_id: d.resource_id,
          binding_id: d.binding_id,
          revision: d.revision,
          title: d.title,
          body: d.body
        }
      )

    fetch_ranked(base, text, after_key, size)
  end

  @doc "对隔离文档直接运行同一个 S1 排名查询，不做领域回读。"
  def fetch_index(text, communities, size), do: fetch_index(text, communities, nil, size)

  @doc "沿同一完整排序键续取隔离文档。"
  def fetch_index(text, communities, after_key, size) do
    base =
      from(d in Document,
        where: d.state == :active and d.community_ref in ^communities,
        select: %{
          type: d.type,
          thread: d.thread,
          resource_id: d.resource_ref,
          binding_id: d.scope_ref,
          revision: d.resource_revision,
          title: coalesce(d.title, ""),
          body: d.plain_text
        }
      )

    fetch_ranked(base, normalize(text), after_key, size, :canonical)
  end

  @doc "隔离候选读取：精确匹配社区与线程组合，返回选版凭据，不返回内容。"
  def fetch_articles(text, scopes, position, size) do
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

    fetch_ranked(base, normalize(text), position, size, :canonical)
  end

  defp fetch_ranked(base, text, after_key, size, key_order \\ :legacy) do
    base = from(d in subquery(base))
    matched = Enum.reduce(String.split(text), base, &match_word/2)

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

    query |> order_keys(key_order) |> after_position(after_key, key_order) |> Repo.all()
  end

  defp order_keys(query, :legacy) do
    order_by(query, [d], asc: d.resource_id, asc: d.binding_id)
  end

  defp order_keys(query, :canonical) do
    order_by(query, [d],
      asc: fragment("CASE WHEN ? = 'comment' THEN ?::bigint ELSE 0 END", d.type, d.resource_id),
      asc: fragment("? COLLATE \"C\"", d.resource_id),
      asc: d.binding_id
    )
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

  defp after_position(query, nil, _), do: query

  defp after_position(query, {score, type, thread, id, binding, _}, :canonical) do
    numeric_id = if type == :comment, do: String.to_integer(id), else: 0

    where(
      query,
      [d],
      d.score < ^score or
        (d.score == ^score and
           fragment(
             "ROW(?, ?, CASE WHEN ? = 'comment' THEN ?::bigint ELSE 0 END, ? COLLATE \"C\", ?) > ROW(?, ?, ?::bigint, ? COLLATE \"C\", ?)",
             d.type,
             d.thread,
             d.type,
             d.resource_id,
             d.resource_id,
             d.binding_id,
             type(^type, d.type),
             type(^thread, d.thread),
             ^numeric_id,
             type(^id, :string),
             type(^binding, d.binding_id)
           ))
    )
  end

  defp after_position(query, {score, type, thread, id, binding, _}, :legacy) do
    where(
      query,
      [d],
      d.score < ^score or
        (d.score == ^score and
           fragment(
             "ROW(?, ?, ?, ?) > ROW(?, ?, ?, ?)",
             d.type,
             d.thread,
             d.resource_id,
             d.binding_id,
             ^type,
             ^thread,
             ^id,
             ^binding
           ))
    )
  end

  @doc "仅在测试表读取 PostgreSQL 版本与实际表、索引字节数。"
  def metadata do
    Repo.one(
      from(c in "pg_class",
        where: c.relname == ^@table,
        select: %{
          version: fragment("current_setting('server_version')"),
          table_bytes: fragment("pg_relation_size(?)", c.oid),
          index_bytes: fragment("pg_indexes_size(?)", c.oid)
        }
      )
    )
  end
end
