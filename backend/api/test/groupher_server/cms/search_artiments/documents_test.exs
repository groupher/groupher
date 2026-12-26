defmodule GroupherServer.Test.CMS.SearchArtiments.DocumentsTest do
  @moduledoc "以真实公开选版与审核状态验收索引来源。逻辑实例和修订使用独立夹具。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, FrontDesk, Performance, Repo, Search, Test}

  alias CMS.Model.{
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticlePublicBody,
    ArticleWorkingCopy,
    Comment,
    CommentBody,
    CommentLifecycle
  }

  alias Performance.SqlCapture
  alias Search.Model.Document

  setup do
    {community, article, _, author} = mock_article(:post)
    {:ok, other} = mock_community(author)

    for site <- [community, other] do
      assert {:ok, _} =
               Test.PassportFixture.grant_community(author, site.slug, %{"article.mirror" => true})
    end

    assert {:ok, _} =
             CMS.mirror_article(other, article.id, [], author, community, Ecto.UUID.generate())

    scopes =
      for {site, ref} <- [{community, 7}, {other, 8}], into: %{} do
        binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: site.id)

        {ref,
         %{
           article_id: article.id,
           community_ref: site.ref,
           physical_binding_id: binding.id,
           thread: :post
         }}
      end

    ctx = %Search.Ctx{
      registry: %{},
      purpose: :index,
      actor: nil,
      entry: :index,
      communities: [community.ref, other.ref],
      index_scopes: scopes
    }

    %{ctx: ctx, article: article, author: author, community: community, other: other}
  end

  test "真实同文双绑定及评论，公开版独立于工作副本", fixture do
    %{article: article, community: community, author: author, ctx: ctx} = fixture
    comment = create_comment(fixture, "公开正文")
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)

    assert {:ok, _} =
             CMS.Articles.save_working_copy(
               article,
               community,
               copy.id,
               %{title: "草稿标题", body_bag: mock_body_bag(mock_comment("草稿正文").json)},
               copy.revision,
               author,
               Ecto.UUID.generate()
             )

    assert {:ok, detail} = FrontDesk.article(article.id, community: community)
    assert {:ok, expected} = FrontDesk.project(detail, [:title, :snapshot_id, :plain_text])
    refute expected.title == "草稿标题"

    keys = [
      comment_key(comment, 8),
      article_key(article, 7),
      article_key(article, 8),
      comment_key(comment, 7)
    ]

    assert {:ok, [first, a, b, last]} = CMS.documents(keys, ctx)
    assert Map.take(a, Map.keys(expected)) == expected
    assert Map.take(b, Map.keys(expected)) == expected
    assert a.community_ref == community.ref
    assert b.community_ref == fixture.other.ref
    assert first.plain_text == last.plain_text
    assert first.body_version == 1
    assert first.body_hash == last.body_hash
    assert first.scope_ref == 8 and last.scope_ref == 7
    assert {:ok, _} = Search.persist_documents(Enum.map([first, a, b, last], &version/1))
  end

  test "分页按绑定枚举完整键，拒绝跨绑定与重复输入", fixture do
    %{ctx: ctx, article: article} = fixture
    comments = for text <- ["甲", "乙", "丙"], do: create_comment(fixture, text)
    keys = [article_key(article, 7) | Enum.map(comments, &comment_key(&1, 7))]
    page = %{scope_ref: 7, limit: 2, after: nil}
    assert {:ok, [_, cursor] = first} = CMS.scan_keys(page, ctx)
    assert {:ok, [_, last] = second} = CMS.scan_keys(%{page | after: cursor}, ctx)
    assert first ++ second == keys
    assert {:ok, []} = CMS.scan_keys(%{page | after: last}, ctx)
    assert {:error, :invalid_key} = CMS.scan_keys(%{page | scope_ref: 8, after: last}, ctx)
    assert {:error, :invalid_page} = CMS.scan_keys(%{page | limit: 101}, ctx)
    assert {:error, :duplicate_key} = CMS.documents([cursor, cursor], ctx)
    assert {:error, :invalid_scope} = CMS.documents(keys, %{ctx | purpose: :public})
    assert {:error, :invalid_scope} = CMS.documents(keys, %{ctx | communities: []})

    invalid =
      put_in(ctx.index_scopes[7].physical_binding_id, ctx.index_scopes[8].physical_binding_id)

    assert {:error, :binding_mismatch} = CMS.documents(keys, invalid)
    unknown = {:comment, :post, "9223372036854775807", 7}
    assert {:error, {^unknown, :comment_mismatch}} = CMS.documents([unknown], ctx)
  end

  test "平台审核撤回双绑定，真实删除对应终局", fixture do
    %{ctx: ctx, article: article, author: author} = fixture
    comment = create_comment(fixture, "审核内容")
    keys = [article_key(article, 7), comment_key(comment, 7), comment_key(comment, 8)]
    lifecycle = Repo.get_by!(CommentLifecycle, comment_id: comment.id)

    attrs = %{
      operation_ref: Ecto.UUID.generate(),
      scope_key: "platform",
      type: :manual_hold,
      source_ref: Ecto.UUID.generate(),
      source: :human,
      applied_at: DateTime.utc_now(:second)
    }

    assert {:ok, _} =
             Repo.transact_result(fn ->
               CMS.Comments.Lifecycle.apply_review_block(lifecycle, attrs)
             end)

    assert {:ok, [%{state: :active}, %{state: :withdrawn} = a, %{state: :withdrawn} = b]} =
             CMS.documents(keys, ctx)

    refute Map.has_key?(a, :plain_text)
    refute Map.has_key?(b, :body_hash)
    deleted = create_comment(fixture, "删除内容")
    assert {:ok, _} = CMS.Comments.delete_comment(deleted, author, Ecto.UUID.generate())

    assert {:ok, [%{state: :deleted}, %{state: :deleted}]} =
             CMS.documents([comment_key(deleted, 7), comment_key(deleted, 8)], ctx)
  end

  test "缺失公开投影返回错误，空正文保持有效", %{ctx: ctx, article: article} do
    key = article_key(article, 7)
    query = from(b in ArticlePublicBody, where: b.article_id == ^article.id)
    assert {1, _} = Repo.update_all(query, set: [plain_text: ""])
    assert {:ok, [%{state: :active, plain_text: ""}]} = CMS.documents([key], ctx)
    assert {1, _} = Repo.delete_all(query)
    assert {:error, {^key, %{details: %{field: :plain_text}}}} = CMS.documents([key], ctx)
  end

  test "单绑定与双绑定批量组装固定 SQL", fixture do
    %{ctx: ctx, article: article} = fixture
    comments = batch_comments(fixture)
    keys = for ref <- [7, 8], comment <- comments, do: comment_key(comment, ref)

    for size <- [1, 10, 50, 100] do
      {{:ok, rows}, evidence} =
        SqlCapture.capture(article.id, "documents", fn ->
          CMS.documents(Enum.take(keys, size), ctx)
        end)

      assert length(rows) == size
      counts = SqlCapture.counts(evidence.queries)
      assert counts["sql-count"] == 4
      IO.inspect({size, counts["sql-count"], counts["query-us"]}, label: "S2.2")
    end
  end

  test "已发布 Doc 缺少公开正文，文章和同绑定评论均拒绝整批", %{ctx: ctx} do
    %{doc: doc, ctx: ctx, keys: [article, comment] = keys} = doc_sources(ctx)

    {{:ok, [%{state: :active}, %{state: :active}]}, evidence} =
      SqlCapture.capture(doc.id, "doc_sources", fn -> CMS.documents(keys, ctx) end)

    counts = SqlCapture.counts(evidence.queries)
    assert counts["sql-count"] == 4
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "Doc 公开选版")
    assert {1, _} = Repo.delete_all(from(b in ArticlePublicBody, where: b.article_id == ^doc.id))
    assert {:error, {key, :missing_public_body}} = CMS.documents(keys, ctx)
    assert key in keys
    assert {:error, {^article, :missing_public_body}} = CMS.documents([article], ctx)
    assert {:error, {^comment, :missing_public_body}} = CMS.documents([comment], ctx)
  end

  test "已发布 Doc 公开正文错版，整批拒绝且不返回部分结果", %{ctx: ctx} do
    %{doc: doc, ctx: ctx, keys: [article, comment], author: author, community: community} =
      doc_sources(ctx)

    previous = Repo.get!(ArticlePublic, doc.id)

    assert {:ok, next} =
             CMS.Seeds.Docs.update(
               community,
               doc.id,
               %{title: "下一版"},
               author,
               Ecto.UUID.generate()
             )

    refute next.snapshot_id == previous.snapshot_id

    assert {1, _} =
             Repo.update_all(from(b in ArticlePublicBody, where: b.article_id == ^doc.id),
               set: [snapshot_id: previous.snapshot_id]
             )

    assert {:error, {key, :missing_public_body}} = CMS.documents([article, comment], ctx)
    assert key in [article, comment]
    assert {:error, {^article, :missing_public_body}} = CMS.documents([article], ctx)
    assert {:error, {^comment, :missing_public_body}} = CMS.documents([comment], ctx)
    post = {:article, :post, ctx.index_scopes[7].article_id, 7}
    assert {:ok, [%{state: :active}]} = CMS.documents([post], ctx)
    assert {:error, {^article, :missing_public_body}} = CMS.documents([article, post], ctx)
    assert {:error, {^comment, :missing_public_body}} = CMS.documents([post, comment], ctx)
  end

  test "Doc 真实审核撤权和撤回均只撤出有效文档", %{ctx: ctx} do
    %{doc: doc, ctx: ctx, keys: keys} = doc_sources(ctx)
    assert {:ok, [%{state: :active}, %{state: :active}]} = CMS.documents(keys, ctx)

    hold =
      Repo.insert!(%CMS.Model.ArticleReviewBlock{
        article_id: doc.id,
        type: :human_review_hold,
        source: :request,
        source_ref: Ecto.UUID.generate(),
        applied_at: DateTime.utc_now(:second)
      })

    assert {:ok, [%{state: :withdrawn}, %{state: :withdrawn}]} = CMS.documents(keys, ctx)
    Repo.delete!(hold)
    assert {:ok, [%{state: :active}, %{state: :active}]} = CMS.documents(keys, ctx)
    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: doc.id)
    assert {:ok, _} = CMS.Articles.Lifecycle.transition(doc, :draft, lifecycle.version)
    assert {:ok, [%{state: :withdrawn}, %{state: :withdrawn}]} = CMS.documents(keys, ctx)
  end

  test "文章回收站状态可恢复，已删评论保持终局", fixture do
    %{ctx: ctx, article: article, author: author} = fixture
    comment = create_comment(fixture, "保留终局")
    assert {:ok, _} = CMS.Comments.delete_comment(comment, author, Ecto.UUID.generate())
    keys = [article_key(article, 7), comment_key(comment, 7)]
    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: article.id)

    assert {:ok, deleted} =
             CMS.Articles.Lifecycle.transition(article, :deleted, lifecycle.version)

    assert {:ok, [%{state: :withdrawn}, %{state: :deleted}] = withdrawn} =
             CMS.documents(keys, ctx)

    assert {:ok, _} = Search.persist_documents(Enum.map(withdrawn, &revision(&1, 1)))

    assert {:ok, _} = CMS.Articles.Lifecycle.transition(article, :published, deleted.version)
    assert {:ok, [%{state: :active}, %{state: :deleted}] = restored} = CMS.documents(keys, ctx)
    assert {:ok, _} = Search.persist_documents(Enum.map(restored, &revision(&1, 2)))
    assert {:ok, [key]} = Search.Documents.active_keys(fixture.community.ref, 2)
    assert key == article_key(article, 7)
  end

  test "独立重建对照双绑定、重新发布、正文换词和评论终局", fixture do
    %{ctx: ctx, article: article, author: author} = fixture
    comment = create_comment(fixture, "独立评论")
    article_keys = for ref <- [7, 8], do: article_key(article, ref)
    comment_keys = for ref <- [7, 8], do: comment_key(comment, ref)
    keys = article_keys ++ comment_keys

    publish_title(fixture, "Docker 安装教程")
    compare_rebuild(fixture, keys, 1, keys, article_keys, [], comment_keys)

    lifecycle = Repo.get_by!(ArticleLifecycle, article_id: article.id)
    assert {:ok, draft} = CMS.Articles.Lifecycle.transition(article, :draft, lifecycle.version)
    compare_rebuild(fixture, keys, 2, [], [], [], [])

    assert {:ok, _} = CMS.Articles.Lifecycle.transition(article, :published, draft.version)
    compare_rebuild(fixture, keys, 3, keys, article_keys, [], comment_keys)

    publish_title(fixture, "Kubernetes 安装教程")
    compare_rebuild(fixture, keys, 4, keys, [], article_keys, comment_keys)

    assert {:ok, _} = CMS.Comments.delete_comment(comment, author, Ecto.UUID.generate())
    compare_rebuild(fixture, comment_keys, 5, article_keys, [], article_keys, [])
    assert {:ok, [%{state: :deleted}, %{state: :deleted}]} = CMS.documents(comment_keys, ctx)
  end

  defp doc_sources(ctx) do
    {community, doc, _, author} = mock_article(:doc)
    binding = Repo.get_by!(ArticleBinding, article_id: doc.id, community_id: community.id)

    scope = %{
      article_id: doc.id,
      community_ref: community.ref,
      physical_binding_id: binding.id,
      thread: :doc
    }

    ctx = %{
      ctx
      | communities: [community.ref | ctx.communities],
        index_scopes: Map.put(ctx.index_scopes, 9, scope)
    }

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :doc,
        article_inner_id(doc, community),
        mock_comment("Doc 讨论"),
        author,
        Ecto.UUID.generate()
      )

    keys = [{:article, :doc, doc.id, 9}, {:comment, :doc, Integer.to_string(comment.id), 9}]
    %{doc: doc, ctx: ctx, keys: keys, author: author, community: community}
  end

  defp publish_title(%{article: article, author: author, community: community}, title) do
    copy = Repo.get_by!(ArticleWorkingCopy, article_id: article.id, scope_type: :default)
    public = Repo.get!(ArticlePublic, article.id)
    attrs = %{title: title, body_bag: mock_body_bag(mock_rich_text("部署说明"))}

    assert {:ok, saved} =
             CMS.Articles.save_working_copy(
               article,
               community,
               copy.id,
               attrs,
               copy.revision,
               author,
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             CMS.Gate.RateLimit.Publish.mock_publish_throttle_attr(
               :last_publish_time,
               author,
               minutes: -CMS.Gate.RateLimit.Publish.Config.publish_throttle().interval_minutes
             )

    source = %{working_copy_id: saved.id, revision: saved.revision}

    assert {:ok, _} =
             CMS.Articles.publish_article(
               article,
               community,
               source,
               public.snapshot_id,
               author,
               Ecto.UUID.generate()
             )
  end

  defp compare_rebuild(
         %{article: article, ctx: ctx},
         changed,
         revision,
         expected,
         old,
         new,
         comments
       ) do
    assert {:ok, projected} = CMS.documents(changed, ctx)
    assert {:ok, _} = Search.persist_documents(Enum.map(projected, &revision(&1, revision)))
    query = from(d in Document, where: d.article_id == ^article.id and d.state == :active)
    incremental = snapshot(query)
    assert MapSet.new(Map.keys(incremental)) == MapSet.new(expected)
    words = [{"docker", old}, {"kubernetes", new}, {"安装教程", old ++ new}, {"独立评论", comments}]
    assert_hits(query, words)

    # 仅移除沙箱内该夹具的有效文档，保留全部撤回和终局记录。
    {count, _} = Repo.delete_all(query)
    assert count == length(expected)
    keys = for ref <- [7, 8], key <- scan_pages(ctx, ref, nil), do: key
    assert {:ok, all} = CMS.documents(keys, ctx)
    assert {:ok, _} = Search.persist_documents(Enum.map(all, &revision(&1, revision)))
    assert snapshot(query) == incremental
    assert_hits(query, words)
  end

  defp scan_pages(ctx, ref, cursor) do
    assert {:ok, keys} = CMS.scan_keys(%{scope_ref: ref, limit: 1, after: cursor}, ctx)

    case keys do
      [] -> []
      [key] -> [key | scan_pages(ctx, ref, key)]
    end
  end

  defp revision(row, stage) do
    parent = min(stage, 4)
    resource = if row.type == :article, do: parent, else: if(stage == 5, do: 2, else: 1)
    Map.merge(row, %{article_revision: parent, resource_revision: resource, binding_revision: 1})
  end

  defp snapshot(query) do
    query
    |> Repo.all()
    |> Map.new(fn row ->
      {key(row), Map.drop(Map.from_struct(row), [:__meta__, :inserted_at, :updated_at])}
    end)
  end

  defp assert_hits(query, words) do
    for {word, expected} <- words do
      hits =
        from(d in query,
          where:
            fragment("strpos(?, ?) > 0", d.title, ^word) or
              fragment("strpos(?, ?) > 0", d.plain_text, ^word)
        )

      assert MapSet.new(Repo.all(hits), &key/1) == MapSet.new(expected)
    end
  end

  defp key(row), do: {row.type, row.thread, row.resource_ref, row.scope_ref}

  defp batch_comments(fixture) do
    first = create_comment(fixture, "批量正文")
    source = Repo.get!(Comment, first.id)
    fields = [:article_id, :author_id, :thread, :inserted_at, :updated_at, :meta, :emotions]

    rows =
      for i <- 1..49 do
        Map.merge(Map.take(source, fields), %{
          inner_id: source.inner_id + i,
          floor: source.floor + i
        })
      end

    {49, comments} = Repo.insert_all(Comment, rows, returning: [:id])

    for model <- [CommentLifecycle, CommentBody] do
      original = Repo.get_by!(model, comment_id: first.id)
      fields = model.__schema__(:fields) -- [:id, :comment_id]

      rows =
        for comment <- comments, do: Map.put(Map.take(original, fields), :comment_id, comment.id)

      {49, _} = Repo.insert_all(model, rows)
    end

    [first | comments]
  end

  defp version(row) do
    Map.merge(row, %{article_revision: 1, binding_revision: 1, resource_revision: 1})
  end

  defp article_key(article, ref), do: {:article, :post, article.id, ref}
  defp comment_key(comment, ref), do: {:comment, :post, Integer.to_string(comment.id), ref}

  defp create_comment(%{community: community, article: article, author: author}, text) do
    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment(text),
        author,
        Ecto.UUID.generate()
      )

    comment
  end
end
