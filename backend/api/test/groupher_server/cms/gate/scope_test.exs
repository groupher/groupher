defmodule GroupherServer.Test.CMS.Gate.ScopeTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.CMS

  alias CMS.Model.{
    Article,
    Comment,
    Community,
    CommunityLifecycle
  }

  alias Ecto.Adapters.SQL
  alias CMS.Gate.Context.Scope.Article, as: ArticleContext
  alias CMS.Gate.Context.Scope.Comment, as: CommentContext
  alias CMS.Gate.Context.Scope.Doc, as: DocContext

  test "Comment all-thread scope is constructed only by all_public" do
    # credo:disable-for-next-line Credo.Check.Refactor.Apply
    assert_raise FunctionClauseError, fn -> apply(CommentContext, :for_thread, [:all]) end

    assert %CommentContext{thread: :all, policy_mode: :public} = CommentContext.all_public()
  end

  test "Comment thread scope validates stable owner Community and policy coordinates" do
    assert %CommentContext{thread: :doc, community_id: 123} =
             CommentContext.for_thread(:doc, community_id: 123)

    assert_raise ArgumentError, ~r/requires community_id/, fn ->
      CommentContext.for_thread(:doc)
    end

    assert_raise ArgumentError, ~r/unsupported options/, fn ->
      CommentContext.for_thread(:doc, unknown_option: :preview)
    end

    assert_raise ArgumentError, ~r/unsupported options/, fn ->
      CommentContext.for_thread(:post, unknown_option: :main)
    end

    assert_raise ArgumentError, ~r/invalid Comment scope policy mode/, fn ->
      CommentContext.for_thread(:post, policy_mode: :unknown, community_id: 123)
    end
  end

  test "Comment scope uses stable community_id and accepts an optional thread coordinate" do
    contextless =
      Comment
      |> select([comment], %{id: comment.id})
      |> CMS.Gate.scope(nil, :list, CommentContext.all_public())

    threaded =
      Comment
      |> select([comment], %{id: comment.id})
      |> CMS.Gate.scope(nil, :list, CommentContext.for_thread(:post, community_id: 123))

    for query <- [contextless, threaded] do
      assert %Ecto.Query{} = query
      {sql, params} = to_sql(query)

      assert sql =~ ~s(JOIN "cms"."communities")
      assert sql =~ ~s(JOIN "cms"."comment_lifecycles")
      refute sql =~ ~s(JOIN "cms"."posts")
      refute sql =~ ~s(JOIN "cms"."blogs")
      refute sql =~ "is_deleted"
      refute sql =~ "is_archived"
      assert sql =~ "pending"
      assert ["active", "read_only"] in params
    end

    {threaded_sql, threaded_params} = to_sql(threaded)
    refute threaded_sql =~ "archived_at"
    assert threaded_sql =~ "thread"
    assert "post" in threaded_params

    doc =
      Comment
      |> CMS.Gate.scope(nil, :list, CommentContext.for_thread(:doc, community_id: 123))

    {doc_sql, _doc_params} = to_sql(doc)
    assert doc_sql =~ ~s(JOIN "cms"."article_lifecycles")
    refute doc_sql =~ "doc_branches"
    assert doc_sql =~ ~r/JOIN "cms"\."docs_collections" AS (\w+).*\1\."archived_at" IS NULL/

    {all_sql, _all_params} = to_sql(contextless)
    assert all_sql =~ ~s(JOIN "cms"."article_lifecycles")
    refute all_sql =~ "doc_branches"
    assert all_sql =~ ~r/JOIN "cms"\."docs_collections" AS (\w+).*\1\."archived_at" IS NULL/
  end

  test "Comment rejects an unknown thread and Document requires a thread" do
    assert {:error, %ErrorCat.Error{reason: :scope_context_missing}} =
             CMS.Gate.scope(Comment, nil, :read, %{thread: :unknown})

    assert {:error, %ErrorCat.Error{reason: :scope_context_missing}} =
             CMS.Gate.scope(Article, nil, :read, %{})
  end

  test "Scope rejects an unknown Context struct as a root mismatch" do
    assert {:error, %ErrorCat.Error{reason: :scope_root_mismatch}} =
             CMS.Gate.scope(Article, nil, :read, %GroupherServer.Accounts.Model.User{})
  end

  test "stable Article scope compiles every thread projection" do
    for thread <- [:post, :blog, :changelog, :doc] do
      context =
        case thread do
          :doc -> DocContext.public()
          _ -> ArticleContext.public(thread)
        end

      query = CMS.Gate.scope(Article, nil, :read, context)
      assert %Ecto.Query{} = query

      {sql, params} = to_sql(query)
      assert sql =~ ~s(FROM "cms"."articles")
      assert sql =~ ~s(JOIN "cms"."communities")
      assert ["active", "read_only"] in params
    end
  end

  test "child scopes reject caller-owned Community and Lifecycle joins" do
    article_query = from(article in Article, join: community in assoc(article, :community))
    comment_query = from(comment in Comment, join: community in assoc(comment, :community))

    assert {:error, %ErrorCat.Error{reason: :scope_binding_conflict}} =
             CMS.Gate.scope(article_query, nil, :read, ArticleContext.public(:post))

    assert {:error, %ErrorCat.Error{reason: :scope_binding_conflict}} =
             CMS.Gate.scope(comment_query, nil, :read, CommentContext.all_public())
  end

  test "Comment scope rejects caller-owned lifecycle bindings" do
    query = from(comment in Comment, as: :gate_community_lifecycle)

    assert {:error, %ErrorCat.Error{reason: :scope_binding_conflict}} =
             CMS.Gate.scope(query, nil, :read, CommentContext.all_public())
  end

  test "scope composes after select, distinct, and group_by" do
    query =
      Comment
      |> join(:inner, [comment], author in assoc(comment, :author))
      |> distinct([_comment, author], author.id)
      |> group_by([comment, author], [comment.id, author.id])
      |> select([_comment, author], author)
      |> CMS.Gate.scope(nil, :list, CommentContext.for_thread(:post, community_id: 123))

    assert %Ecto.Query{} = query
    {sql, _params} = to_sql(query)
    assert sql =~ "GROUP BY"
    assert sql =~ ~s(JOIN "cms"."communities")
  end

  test "scope construction never executes Repo" do
    {:ok, actor} = db_insert(:user)
    handler_id = "gate-scope-query-#{System.unique_integer([:positive])}"
    event = Repo.config() |> Keyword.fetch!(:telemetry_prefix) |> Kernel.++([:query])
    parent = self()

    :ok =
      :telemetry.attach(
        handler_id,
        event,
        fn _event, _measurements, _metadata, _config -> send(parent, :scope_query) end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert %Ecto.Query{} = CMS.Gate.scope(Article, actor, :read, ArticleContext.public(:post))
    assert %Ecto.Query{} = CMS.Gate.scope(Comment, actor, :list, CommentContext.all_public())

    assert %Ecto.Query{} =
             CMS.Gate.scope(Article, actor, :read, DocContext.public())

    refute_receive :scope_query
  end

  test "high-frequency Article and Comment scopes produce valid EXPLAIN plans" do
    queries = [
      Article
      |> CMS.Gate.scope(nil, :list, ArticleContext.public(:post))
      |> where([_article], as(:gate_article_binding).community_id == ^0)
      |> order_by([article], desc: article.active_at)
      |> limit(20),
      Comment
      |> CMS.Gate.scope(nil, :list, CommentContext.all_public())
      |> where([gate_community: community], community.id == ^0)
      |> order_by([comment], desc: comment.inserted_at)
      |> limit(20)
    ]

    for query <- queries do
      {sql, params} = to_sql(query)
      result = SQL.query!(Repo, "EXPLAIN " <> sql, params)

      assert result.rows != []
      assert Enum.all?(result.rows, fn [line] -> is_binary(line) end)
    end
  end

  test "Article scope hides rows when the ancestor Community is suspended" do
    {community, post, _attrs, _user} = mock_article(:post)

    visible_query =
      Article
      |> CMS.Gate.scope(nil, :read, ArticleContext.public(:post))
      |> where([candidate], candidate.id == ^post.id)

    assert Repo.exists?(visible_query)

    Repo.get_by!(CommunityLifecycle, community_id: community.id)
    |> CommunityLifecycle.changeset(%{state: :suspended})
    |> Repo.update!()

    refute Repo.exists?(visible_query)
  end

  test "own-content lists and counts share the public Community boundary" do
    {community, post, _attrs, author} = mock_article(:post, preload: [author: :user])

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment(),
        author,
        Ecto.UUID.generate()
      )

    assert comment.article_id == post.id

    assert {:ok, %{entries: articles}} =
             CMS.Articles.paged_published(
               :post,
               %{},
               %GroupherServer.Pagi.Params.Offset{page: 1, size: 20},
               author
             )

    assert Enum.any?(articles, &(&1.id == post.id))
    assert {:ok, article_count} = CMS.Articles.count_published(:post, author)
    assert article_count > 0

    assert {:ok, %{entries: comments}} =
             CMS.Comments.paged_published_comments(
               author,
               nil,
               %{},
               %GroupherServer.Pagi.Params.Offset{page: 1, size: 20},
               nil
             )

    assert Enum.any?(comments, &(&1.id == comment.id))

    Repo.get_by!(CommunityLifecycle, community_id: community.id)
    |> CommunityLifecycle.changeset(%{state: :suspended})
    |> Repo.update!()

    assert {:ok, %{entries: hidden_articles}} =
             CMS.Articles.paged_published(
               :post,
               %{},
               %GroupherServer.Pagi.Params.Offset{page: 1, size: 20},
               author
             )

    refute Enum.any?(hidden_articles, &(&1.id == post.id))
    assert {:ok, 0} = CMS.Articles.count_published(:post, author)

    assert {:ok, %{entries: hidden_comments}} =
             CMS.Comments.paged_published_comments(
               author,
               nil,
               %{},
               %GroupherServer.Pagi.Params.Offset{page: 1, size: 20},
               nil
             )

    refute Enum.any?(hidden_comments, &(&1.id == comment.id))
  end

  defp to_sql(query), do: SQL.to_sql(:all, Repo, query)
end
