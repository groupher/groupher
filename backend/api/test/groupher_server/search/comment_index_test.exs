defmodule GroupherServer.Search.CommentIndexTest do
  @moduledoc "评论索引暂停消费时，真实 CMS 权威决定两个检索入口的结果。"

  use GroupherServer.TestMate, async: false
  import Ecto.Query

  alias GroupherServer.{CMS, Performance, Repo, Search}
  alias CMS.Model.{ArticleBinding, BindingInstance, CommandReceipt, CommentLifecycle}
  alias CMS.SearchArtiments.{RevisionProjection, Revisions}
  alias Performance.SqlCapture
  alias Search.Model.Document

  setup do
    previous = System.get_env("SCENARIO_SQL_ATTRIBUTION")
    System.put_env("SCENARIO_SQL_ATTRIBUTION", "1")

    on_exit(fn ->
      if previous do
        System.put_env("SCENARIO_SQL_ATTRIBUTION", previous)
      else
        System.delete_env("SCENARIO_SQL_ATTRIBUTION")
      end
    end)

    :ok
  end

  test "同词评论接受增量与重建，旧正文、评论终局和父文章撤回立即失效" do
    # Rebuild 遍历整个索引。只在本测试自动回滚的 Sandbox 内隔离来源集合。
    Repo.delete_all(Document)
    Repo.delete_all(BindingInstance)
    {community, article, _, owner} = mock_article(:post)
    {_, stable_article, _, _} = mock_article(:post, community, owner)
    assert {:ok, author} = db_insert(:user)

    withdrawn = create_indexed_comment(community, article, author)
    deleted = create_indexed_comment(community, stable_article, author)
    edited = create_indexed_comment(community, stable_article, author)
    stable = create_indexed_comment(community, stable_article, author)
    reviewed = create_indexed_comment(community, stable_article, author)

    assert {:ok, registry} = Search.registry([Search.CommentIndex])

    ctx = %Search.Ctx{
      registry: registry,
      purpose: :global_search,
      entry: :global,
      actor: nil,
      communities: [community.ref]
    }

    input = input("needle")
    expected = Enum.sort([withdrawn.key, deleted.key, edited.key, stable.key, reviewed.key])
    assert_entries(input, ctx, expected)

    assert {:ok, %{entries: [first], end_cursor: cursor, has_next_page: true}} =
             Search.run(input, ctx, %{cursor: %{first: 1}})

    assert {:ok, %{entries: remaining}} =
             Search.run(input, ctx, %{cursor: %{first: 5, after: cursor}})

    assert Enum.sort([first.key | Enum.map(remaining, & &1.key)]) == expected
    assert {:ok, _} = Search.Rebuild.run(2)
    assert_entries(input, ctx, expected)
    assert {:error, _} = Search.run(input, ctx, %{cursor: %{first: 1, after: cursor}})

    edit = Ecto.UUID.generate()

    assert {:ok, _} =
             CMS.Comments.update_comment(
               edited.comment,
               mock_comment("replacement"),
               1,
               author,
               edit
             )

    delete = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Comments.delete_comment(deleted.comment, author, delete)
    assert {:ok, _} = CMS.Articles.trash(article, owner)

    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: reviewed.comment.id)
    review = Ecto.UUID.generate()

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, %{
                 operation_ref: review,
                 scope_key: "platform",
                 type: :manual_hold,
                 source_ref: Ecto.UUID.generate(),
                 source: :human,
                 applied_at: DateTime.utc_now(:second)
               })
             end)

    {:ok, query} = Search.Query.decode(input)
    {:ok, [plan]} = Search.Plan.build(query, ctx, :run)
    assert {:ok, %{candidates: stale}} = Search.PgComments.fetch(plan.query, ctx, nil, 16)
    assert Enum.sort(Enum.map(stale, & &1.key)) == expected
    baseline = rows([article.id, stable_article.id])

    {{:ok, :verified}, capture} =
      SqlCapture.capture(community.ref, "评论 S4.1 停流", fn ->
        assert_entries(input, ctx, [stable.key])
        {:ok, :verified}
      end)

    counts = SqlCapture.counts(capture.queries)
    assert capture.status == "collected"

    IO.inspect(
      {counts["sql-count"], counts["query-us"], capture.elapsedUs},
      label: "评论 run/suggest SQL"
    )

    assert {:ok, reader} = db_insert(:user)
    assert_entries(input, %{ctx | actor: reader.id}, [stable.key])
    assert_entries(input, %{ctx | actor: author.id}, Enum.sort([reviewed.key, stable.key]))
    assert Enum.all?(capture.queries, &(&1.verb == "SELECT"))
    assert Enum.count(capture.queries, &String.contains?(&1.normalizedSql, "comment_bodies")) == 2
    assert rows([article.id, stable_article.id]) == baseline

    assert {:ok, _} =
             Repo.transact_result(fn ->
               with {:ok, _} <- record_comment(edit, stable_article, edited.comment, :edit),
                    {:ok, _} <- record_resource(review, stable_article, reviewed.comment, :review),
                    {:ok, _} <- record_comment(delete, stable_article, deleted.comment, :delete),
                    {:ok, _} <- register(article, Ecto.UUID.generate(), :withdraw),
                    {:ok, _} <- index([edited.key, deleted.key, withdrawn.key, reviewed.key]) do
                 {:ok, :done}
               end
             end)

    assert {:ok, %{candidates: [%{key: current}]}} =
             Search.PgComments.fetch(plan.query, ctx, nil, 16)

    assert current == stable.key
    assert_entries(input("replacement"), ctx, [edited.key])
    assert_entries(input, ctx, [stable.key])
  end

  defp create_indexed_comment(community, article, author) do
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: community.id)
    path = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)
    command = Ecto.UUID.generate()

    assert {:ok, fixture} =
             Repo.transact_result(fn ->
               assert {:ok, _} = register_binding(article, binding)

               assert {:ok, comment} =
                        CMS.Comments.create_comment(
                          community,
                          :post,
                          path.inner_id,
                          mock_comment("needle"),
                          author,
                          command
                        )

               assert {:ok, _} = record_comment(command, article, comment, :create)
               key = {:comment, :post, Integer.to_string(comment.id), binding.id}
               assert {:ok, _} = index([key])
               {:ok, %{comment: comment, key: key}}
             end)

    fixture
  end

  defp register_binding(article, binding) do
    Revisions.record_in_transaction(binding.open_operation_ref, [
      %{target_type: :article, article_id: article.id, thread: :post, action: :create},
      %{
        target_type: :binding,
        article_id: article.id,
        thread: :post,
        action: :open,
        scope_ref: binding.id
      }
    ])
  end

  defp register(article, operation, action) do
    Revisions.record_in_transaction(operation, [
      %{target_type: :article, article_id: article.id, thread: :post, action: action}
    ])
  end

  defp record_comment(command, article, comment, action) do
    receipt = Repo.get_by!(CommandReceipt, command_id: command)

    record_resource(receipt.operation_ref, article, comment, action)
  end

  defp record_resource(operation_ref, article, comment, action) do
    Revisions.record_in_transaction(operation_ref, [
      %{
        target_type: :comment,
        article_id: article.id,
        thread: :post,
        action: action,
        comment_id: comment.id
      }
    ])
  end

  defp index(keys) do
    with {:ok, rows} <- RevisionProjection.current_in_transaction(keys) do
      RevisionProjection.persist_current_in_transaction(keys, rows)
    end
  end

  defp rows(ids) do
    Repo.all(from(d in Document, where: d.article_id in ^ids, order_by: [d.type, d.resource_ref]))
  end

  defp assert_entries(input, ctx, expected) do
    assert {:ok, %{entries: entries}} = Search.run(input, ctx, nil)
    assert {:ok, [%{hits: hits}]} = Search.suggest(input, ctx)
    assert Enum.sort(Enum.map(entries, & &1.key)) == expected
    assert Enum.sort(Enum.map(hits, & &1.key)) == expected
  end

  defp input(text) do
    filters =
      for {field, value} <- [{"type", "comment"}, {"thread", "post"}, {"state", "visible"}],
          do: %{"field" => field, "op" => "eq", "value" => value}

    %{
      "version" => 1,
      "text" => text,
      "sources" => [%{"resource" => "artiment", "filter" => %{"and" => filters}}]
    }
  end
end
