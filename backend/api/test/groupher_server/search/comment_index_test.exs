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

  test "评论相关性、同分续页和跨类型公共状态标签保持当前授权" do
    {community, article, _, owner} = mock_article(:post)
    peripheral = create_indexed_comment(community, article, owner, "needle and target")
    phrase_a = create_indexed_comment(community, article, owner, "near needle target")
    phrase_b = create_indexed_comment(community, article, owner, "another needle target")
    exact = create_indexed_comment(community, article, owner, "needle target")

    ties =
      Enum.sort_by([phrase_a.key, phrase_b.key], fn {_, _, id, _} -> String.to_integer(id) end)

    expected = [exact.key | ties] ++ [peripheral.key]

    assert {:ok, registry} = Search.registry([Search.CommentIndex])

    ctx = %Search.Ctx{
      registry: registry,
      purpose: :global_search,
      entry: :global,
      actor: nil,
      communities: [community.ref]
    }

    visible_or_published = %{
      "field" => "state",
      "op" => "in",
      "value" => ["visible", "published"]
    }

    not_archived = %{"not" => %{"field" => "state", "op" => "eq", "value" => "archived"}}
    input = input("needle target", visible_or_published)

    {keys, _} =
      Enum.map_reduce(1..4, nil, fn page, after_cursor ->
        cursor = %{first: 1, after: after_cursor}

        assert {:ok, %{entries: [hit], end_cursor: next, has_next_page: has_next}} =
                 Search.run(input, ctx, %{cursor: cursor})

        assert has_next == page < 4
        {hit.key, next}
      end)

    assert keys == expected

    assert {:ok, %{entries: confirmed}} =
             Search.run(input("needle target", not_archived), ctx, nil)

    assert Enum.map(confirmed, & &1.key) == expected

    assert {:ok, %{entries: []}} =
             Search.run(
               input("needle target", %{"field" => "state", "op" => "eq", "value" => "published"}),
               ctx,
               nil
             )

    assert {:ok, %{end_cursor: cursor}} = Search.run(input, ctx, %{cursor: %{first: 1}})
    assert {:ok, _} = CMS.Comments.delete_comment(phrase_a.comment, owner, Ecto.UUID.generate())

    assert {:ok, %{entries: remaining}} =
             Search.run(input, ctx, %{cursor: %{first: 4, after: cursor}})

    assert Enum.map(remaining, & &1.key) == [phrase_b.key, peripheral.key]
  end

  test "同分评论的 2 和 10 按数值顺序分页" do
    {community, article, _, _} = mock_article(:post)
    binding = Repo.get_by!(BindingInstance, article_id: article.id, community_id: community.id)
    scope = binding.id

    for id <- ["2", "10"] do
      Repo.insert!(%Document{
        type: :comment,
        thread: :post,
        resource_ref: id,
        scope_ref: scope,
        article_id: article.id,
        community_ref: community.ref,
        article_revision: 1,
        binding_revision: 1,
        resource_revision: 1,
        state: :active,
        plain_text: "numericneedle",
        body_version: 1,
        body_hash: String.duplicate("0", 64)
      })
    end

    query = %{
      scopes: [%{community: community.ref, selectors: %{type: :comment, thread: :post}}],
      text: "numericneedle"
    }

    assert {:ok, %{candidates: [%{key: {:comment, :post, "2", ^scope}, position: position}]}} =
             Search.PgComments.fetch(query, nil, nil, 1)

    assert position == [2, "post", 2, scope]

    assert {:ok, %{candidates: [%{key: {:comment, :post, "10", ^scope}}]}} =
             Search.PgComments.fetch(query, nil, position, 1)
  end

  defp create_indexed_comment(community, article, author, text \\ "needle") do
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
                          mock_comment(text),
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

  defp input(text, state \\ %{"field" => "state", "op" => "eq", "value" => "visible"}) do
    filters =
      for {field, value} <- [{"type", "comment"}, {"thread", "post"}],
          do: %{"field" => field, "op" => "eq", "value" => value}

    %{
      "version" => 1,
      "text" => text,
      "sources" => [%{"resource" => "artiment", "filter" => %{"and" => filters ++ [state]}}]
    }
  end
end
