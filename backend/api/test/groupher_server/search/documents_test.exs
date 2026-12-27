Code.require_file("../../performance/search_s1/engine.exs", __DIR__)

defmodule GroupherServer.Search.DocumentsTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Performance, Repo, Search}
  alias Performance.SqlCapture
  alias Search.Documents
  alias Search.Model.{Document, IndexState}

  setup do
    :ok = Sandbox.checkout(Repo)
    id = Ecto.UUID.generate()

    article = %{
      article_id: id,
      resource_ref: id,
      community_ref: Ecto.UUID.generate(),
      scope_ref: 7,
      type: :article,
      thread: :post,
      state: :active,
      article_revision: 1,
      binding_revision: 7,
      resource_revision: 1,
      snapshot_id: Ecto.UUID.generate(),
      title: "  Mixed  CASE ",
      plain_text: ""
    }

    comment =
      article
      |> Map.drop([:title, :snapshot_id])
      |> Map.merge(%{
        type: :comment,
        resource_ref: "2",
        resource_revision: 10,
        body_hash: String.duplicate("a", 64),
        body_version: 1,
        plain_text: " 手册  API\n"
      })

    %{article: article, comment: comment}
  end

  test "空正文、规范化重放、同版本冲突与整批回滚", %{article: a} do
    assert {:ok, outcomes} = Search.persist_documents([a])
    assert Map.values(outcomes) == [:inserted]
    assert {:ok, replay} = Search.persist_documents([%{a | title: "mixed case"}])
    assert Map.values(replay) == [:unchanged]

    assert {:error, :revision_conflict} =
             Search.persist_documents([%{a | title: "new"}, %{a | scope_ref: 8}])

    assert {:error, :identity_conflict} =
             Search.persist_documents([%{a | community_ref: "different"}])

    assert [%{title: "mixed case", plain_text: "", scope_ref: 7}] = rows(a)
  end

  test "S1 同分评论按数值键排序，文章按 UUID 字节序排序", %{article: article, comment: comment} do
    ids = ["aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", "99999999-9999-4999-8999-999999999999"]

    articles =
      for id <- ids, do: %{article | article_id: id, resource_ref: id, title: "手册"}

    comments = for id <- ["10", "9"], do: %{comment | resource_ref: id}
    assert {:ok, _} = Search.persist_documents(articles ++ comments)

    rows = SearchS1.Engine.fetch_index("手册", [article.community_ref], 10)
    assert Enum.map(rows, &elem(&1, 3)) == Enum.reverse(ids) ++ ["9", "10"]
    assert [_, _, cursor] = first = SearchS1.Engine.fetch_index("手册", [article.community_ref], 3)
    assert elem(cursor, 3) == "9"
    assert [next] = SearchS1.Engine.fetch_index("手册", [article.community_ref], cursor, 3)
    assert first ++ [next] == rows
    assert SearchS1.Engine.fetch_index("手册", [article.community_ref], next, 3) == []
  end

  test "逐维拒旧和交叉重取，永久删除不随父级恢复", %{comment: c} do
    assert {:ok, _} = Search.persist_documents([c])
    assert {:error, :stale_revision} = Search.persist_documents([%{c | resource_revision: 9}])

    assert {:error, :refresh_required} =
             Search.persist_documents([%{c | resource_revision: 11, binding_revision: 6}])

    assert [%{plain_text: "手册 api"}] = rows(c)
    deleted = %{retire(c, :deleted) | resource_revision: 11, binding_revision: 8}
    assert {:ok, _} = Search.persist_documents([deleted])
    assert {:error, :terminal_deleted} = Search.persist_documents([%{c | binding_revision: 9}])

    assert {:error, :refresh_required} =
             Search.persist_documents([%{deleted | resource_revision: 10, binding_revision: 9}])

    assert {:ok, _} = Search.persist_documents([%{deleted | binding_revision: 9}])
    assert [%{state: :deleted, plain_text: nil, body_hash: nil, body_version: nil}] = rows(c)
    assert {:ok, []} = Documents.active_keys(c.community_ref, 10)
  end

  test "评论先删除再收到旧编辑，其他键仍可更新", %{comment: c} do
    deleted = %{retire(c, :deleted) | resource_revision: 11}
    other = %{c | resource_ref: "10"}
    assert {:ok, _} = Search.persist_documents([deleted, other])
    assert {:error, :terminal_deleted} = Search.persist_documents([c])

    assert {:error, :identity_conflict} =
             Search.persist_documents([%{other | article_id: Ecto.UUID.generate()}])

    edited = %{other | resource_revision: 11, body_version: 2, plain_text: "新正文"}
    assert {:ok, _} = Search.persist_documents([edited])
    assert {:error, :stale_revision} = Search.persist_documents([other])
    assert {:ok, [{:comment, :post, "10", 7}]} = Documents.active_keys(c.community_ref, 10)

    assert %{plain_text: "新正文", body_version: 2} =
             Repo.get_by!(Document, article_id: c.article_id, resource_ref: "10")
  end

  test "撤回恢复及迁出迁回保留原实例终局", %{article: a} do
    assert {:ok, _} = Search.persist_documents([a, %{a | scope_ref: 8}])
    assert {:ok, _} = Search.persist_documents([%{retire(a, :withdrawn) | binding_revision: 8}])
    assert {:ok, [{:article, :post, _, 8}]} = Documents.active_keys(a.community_ref, 10)
    assert {:ok, _} = Search.persist_documents([%{a | binding_revision: 9}])

    assert {:ok, _} =
             Search.persist_documents([
               %{retire(a, :deleted) | binding_revision: 10},
               %{a | scope_ref: 9}
             ])

    assert {:error, :terminal_deleted} = Search.persist_documents([%{a | binding_revision: 11}])

    assert {:ok, [{:article, :post, _, 8}, {:article, :post, _, 9}]} =
             Documents.active_keys(a.community_ref, 10)
  end

  test "同分键按规范 UUID、评论数值、逻辑实例排序", %{article: a, comment: c} do
    max = "9223372036854775807"

    assert {:ok, _} =
             Search.persist_documents([
               %{c | resource_ref: max},
               %{c | resource_ref: "10"},
               %{c | scope_ref: 9},
               c,
               a
             ])

    assert {:ok, keys} = Documents.active_keys(a.community_ref, 5)

    assert Enum.map(keys, fn {_, _, ref, scope} -> {ref, scope} end) ==
             [{a.article_id, 7}, {"2", 7}, {"2", 9}, {"10", 7}, {max, 7}]
  end

  test "缺证、非法键、重复和超批量在写入前拒绝", %{comment: c} do
    for row <- [
          %{c | resource_ref: "01"},
          %{c | resource_ref: "9223372036854775808"},
          %{c | plain_text: nil},
          %{c | body_hash: nil},
          %{c | scope_ref: 0},
          %{c | article_revision: 0},
          %{c | plain_text: <<0>>},
          %{c | state: :deleted}
        ] do
      assert {:error, :invalid_document} = Search.persist_documents([c, row])
    end

    assert {:error, :duplicate_key} = Search.persist_documents([c, c])
    assert {:error, :invalid_batch} = Search.persist_documents(List.duplicate(c, 101))
    assert [] = rows(c)
  end

  test "重建期间阻断普通读写", %{article: a} do
    assert {:ok, _} = Search.persist_documents([a])

    assert {1, _} =
             Repo.update_all(from(s in IndexState, where: s.index_name == "artiments"),
               set: [state: :rebuilding]
             )

    assert {:error, :index_unavailable} = Search.persist_documents([a])
    assert {:error, :index_unavailable} = Documents.active_keys(a.community_ref, 1)
  end

  test "数据库约束拦截绕过应用的非规范键", %{comment: c} do
    now = DateTime.utc_now(:second)
    {:ok, row} = Document.prepare(c)

    assert_raise Postgrex.Error, ~r/documents_identity_check/, fn ->
      Repo.insert_all(Document, [
        Map.merge(row, %{resource_ref: "01", inserted_at: now, updated_at: now})
      ])
    end
  end

  test "数据库拒绝删除标记保留正文", %{comment: c} do
    assert {:ok, _} = Search.persist_documents([c])

    assert_raise Postgrex.Error, ~r/documents_content_check/, fn ->
      Repo.update_all(from(d in Document, where: d.article_id == ^c.article_id),
        set: [state: :deleted]
      )
    end
  end

  test "批量首次写入与更新的 SQL 数不随文档数量增长", %{comment: c} do
    for size <- [1, 10, 50, 100] do
      batch = for i <- 1..size, do: %{c | resource_ref: Integer.to_string(size * 100 + i)}

      for {op, input, expected} <- [
            {"insert", batch, 4},
            {"update", Enum.map(batch, &%{&1 | binding_revision: 8}), 5}
          ] do
        {{:ok, result}, evidence} =
          SqlCapture.capture(c.article_id, op, fn -> Search.persist_documents(input) end)

        assert map_size(result) == size
        counts = SqlCapture.counts(evidence.queries)
        assert counts["sql-count"] == expected
        assert Enum.count(evidence.queries, &(&1.source == "writer_state")) == 1
        IO.inspect({size, op, counts["sql-count"], counts["query-us"]}, label: "S2.1")
      end
    end
  end

  test "独立连接同键首次写入只建立一行", %{comment: c} do
    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from(d in Document, where: d.article_id == ^c.article_id))
      end)
    end)

    parent = self()

    tasks =
      for _ <- 1..2 do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            send(parent, :ready)

            receive do
              :start -> Search.persist_documents([c])
            end
          end)
        end)
      end

    for _ <- tasks, do: assert_receive(:ready, 2_000)
    for task <- tasks, do: send(task.pid, :start)

    outcomes =
      for task <- tasks do
        {:ok, result} = Task.await(task)
        Map.values(result)
      end

    assert Enum.sort(outcomes) == [[:inserted], [:unchanged]]
    assert [%{state: :active}] = rows(c)
  end

  defp rows(a), do: Repo.all(from(d in Document, where: d.article_id == ^a.article_id))

  defp retire(row, state) do
    row
    |> Map.drop([:snapshot_id, :title, :plain_text, :body_version, :body_hash])
    |> Map.put(:state, state)
  end
end
