defmodule GroupherServer.Search.StructuredTest do
  @moduledoc "结构化检索使用真实授权、当前统计和社区绑定，独立于索引。"
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Pagi, Repo, Search, Performance, Test}
  alias CMS.Interactions.Model.{ReactionStats, StatsPublicationFence}
  alias CMS.Model.{Article, ArticleReviewBlock, Comment}
  alias CMS.Model.Interaction.RoaringBitmap
  alias Helper.ORM.Pagi.Config
  alias Performance.SqlCapture

  require RoaringBitmap

  setup do
    {community, article, _, author} = mock_article(:post)
    {:ok, other} = mock_community(author)

    for site <- [community, other] do
      assert {:ok, _} =
               Test.PassportFixture.grant_community(author, site.slug, %{
                 "article.mirror" => true,
                 "article.move" => true,
                 "article.unmirror" => true
               })
    end

    assert {:ok, _} =
             CMS.mirror_article(other, article.id, [], author, community, Ecto.UUID.generate())

    {:ok, registry} = Search.registry([CMS])

    ctx = %Search.Ctx{
      registry: registry,
      purpose: :global_search,
      entry: :global,
      actor: author.id,
      communities: [community.ref, other.ref]
    }

    %{ctx: ctx, article: article, community: community, other: other, author: author}
  end

  test "文章双绑定精确计数与标签隔离，分页配置只取入口", fixture do
    %{ctx: ctx, article: article, community: community, author: author} = fixture
    input = query("article", leaf("state", "published"))

    assert {:ok, %{total_count: 2, entries: [first, second], size: 20}} =
             Search.run(input, ctx, nil)

    assert first.id == article.id and second.id == article.id
    assert first.binding_id > second.binding_id
    assert MapSet.new([first.community_ref, second.community_ref]) == MapSet.new(ctx.communities)

    assert {:ok, %{total_count: 2, entries: [^first]}} =
             Search.run(input, ctx, %{offset: %{page: 1, size: 1}})

    assert {:ok, %{total_count: 2, entries: [^second]}} =
             Search.run(input, ctx, %{offset: %{page: 2, size: 1}})

    assert {:error, Pagi.invalid_config_context()} ==
             Search.run(input, ctx, %{offset: %{config_revision: 0}})

    assert {:ok, [%{hits: [^first]}]} = Search.suggest(input, %{ctx | suggest_limit: 1})

    assert {:ok, %{total_count: 0, entries: []}} =
             Search.run(Map.put(input, "communities", []), ctx, nil)

    config = %{Config.default() | api: :cursor, default_size: 1, revision: 12}
    list = %{ctx | entry: {:list, config}}

    assert {:ok, %{entries: [^first], has_next_page: true, end_cursor: cursor}} =
             Search.run(input, list, nil)

    assert {:ok, %{entries: [^second], has_next_page: false}} =
             Search.run(input, list, %{cursor: %{after: cursor, config_revision: 12}})

    assert {:error, Pagi.config_mismatch(%{mismatch: :revision})} ==
             Search.run(input, list, %{cursor: %{after: cursor, config_revision: 11}})

    assert {:error, Pagi.invalid_config_context()} ==
             Search.run(input, list, %{cursor: %{after: cursor}})

    {:ok, tag} =
      CMS.Communities.create_tag(
        community,
        :post,
        mock_attrs(:community_tag),
        author,
        Ecto.UUID.generate()
      )

    {:ok, _} = CMS.Communities.set_tag(article, tag.id, author, Ecto.UUID.generate())

    assert {:ok, %{total_count: 1, entries: [tagged]}} =
             Search.run(query("article", leaf("tag", tag.slug)), ctx, nil)

    assert tagged.community_ref == community.ref
  end

  test "发现后禁用 Docs，两个入口均拒绝且不查询内容", %{ctx: ctx} do
    {community, doc, _, owner} = mock_article(:doc)
    ctx = %{ctx | communities: [community.ref], actor: owner.id}
    input = query("article", leaf("state", "published"), "doc")

    assert {:ok, %{artiment: scopes}} = Search.capabilities(ctx)
    assert Enum.any?(scopes, &(&1.selectors == %{type: :article, thread: :doc}))

    assert {:ok, %{entries: [%{id: id}]}} = Search.run(input, ctx, nil)
    assert id == doc.id
    assert {:ok, [%{hits: [%{id: ^id}]}]} = Search.suggest(input, ctx)

    assert {:ok, _} =
             CMS.Dashboard.update(community, :enable, %{doc: false}, owner, Ecto.UUID.generate())

    for {entry, execute} <- [
          {"run", fn -> Search.run(input, ctx, nil) end},
          {"suggest", fn -> Search.suggest(input, ctx) end}
        ] do
      assert {{:error, :capability_unavailable}, capture} =
               SqlCapture.capture(community.ref, entry, execute)

      assert [%{source: "communities", verb: "SELECT"}] = capture.queries
      IO.inspect(SqlCapture.counts(capture.queries)["query-us"], label: "Docs 撤权 #{entry} SQL µs")
    end
  end

  test "移动合并后只返回当前绑定，旧社区查询为空", fixture do
    %{ctx: ctx, article: article, community: source, other: destination, author: author} = fixture
    input = query("article", leaf("state", "published"))
    assert {:ok, %{entries: entries, total_count: 2}} = Search.run(input, ctx, nil)
    target = Enum.find(entries, &(&1.community_ref == destination.ref))

    assert {:ok, _} =
             CMS.move_article(source, destination, article.id, [], author, Ecto.UUID.generate())

    assert {:ok, %{entries: [^target], total_count: 1}} = Search.run(input, ctx, nil)
    assert {:ok, [%{hits: [^target]}]} = Search.suggest(input, ctx)

    old_scope = Map.put(input, "communities", [source.ref])
    assert {:ok, %{entries: [], total_count: 0}} = Search.run(old_scope, ctx, nil)
    assert {:ok, [%{hits: []}]} = Search.suggest(old_scope, ctx)
  end

  test "评论按活动父绑定与近七天过滤，撤权后重新确认", fixture do
    %{ctx: ctx, community: community, article: article, author: author} = fixture

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(article, community),
        mock_comment("七天内"),
        author,
        Ecto.UUID.generate()
      )

    input = query("comment", leaf("inserted_at", "7d", "within"))
    assert {:ok, %{total_count: 2, entries: [first, second]}} = Search.run(input, ctx, nil)
    assert first.id == comment.id and second.id == comment.id
    assert first.binding_id > second.binding_id

    list = %{
      ctx
      | entry: {:list, %{Config.default() | api: :cursor, default_size: 1, revision: 3}}
    }

    assert {:ok, %{entries: [^first], end_cursor: cursor}} = Search.run(input, list, nil)
    params = %{cursor: %{after: cursor, config_revision: 3}}
    assert {:ok, %{entries: [^second], end_cursor: tail}} = Search.run(input, list, params)
    assert {:ok, start} = Helper.ORM.Pagi.CursorCodec.decode(cursor)
    assert {:ok, finish} = Helper.ORM.Pagi.CursorCodec.decode(tail)
    assert start.fingerprint == finish.fingerprint
    assert {:error, _} = Search.run(input, %{list | actor: nil}, params)

    assert {:ok, %{total_count: 0}} =
             Search.run(query("comment", leaf("state", "published")), ctx, nil)

    assert {:ok, %{entries: [single]}} =
             Search.run(Map.put(input, "communities", [community.ref]), ctx, nil)

    assert single.community_ref == community.ref
    assert {:error, :invalid_filter} = Search.run(query("comment", leaf("upvotes", 1)), ctx, nil)
    assert {:error, :capability_unavailable} = Search.run(Map.put(input, "text", "七天内"), ctx, nil)

    assert {1, _} =
             Repo.update_all(from(c in Comment, where: c.id == ^comment.id),
               set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -8, :day)]
             )

    assert {:ok, %{total_count: 0}} = Search.run(input, ctx, nil)

    assert {:ok, %{total_count: 2}} =
             Search.run(query("comment", leaf("state", "visible")), ctx, nil)

    Repo.insert!(%ArticleReviewBlock{
      article_id: article.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:ok, %{total_count: 0}} =
             Search.run(query("comment", leaf("state", "visible")), ctx, nil)
  end

  test "票数真实零值与未就绪分离，NOT 和 OR 不绕过", %{ctx: ctx, article: article} do
    zero = leaf("upvotes", 0)
    threshold = leaf("upvotes", 10, "gte")
    assert {:ok, %{total_count: 2}} = Search.run(query("article", zero), ctx, nil)
    assert {:ok, %{total_count: 0}} = Search.run(query("article", threshold), ctx, nil)
    put_votes(article, 11)

    {{:ok, %{total_count: 2}}, evidence} =
      SqlCapture.capture(article.id, "votes", fn ->
        Search.run(query("article", threshold), ctx, nil)
      end)

    counts = SqlCapture.counts(evidence.queries)
    IO.inspect({counts["sql-count"], counts["query-us"]}, label: "S3.4")
    assert {:ok, %{total_count: 0}} = Search.run(query("article", zero), ctx, nil)
    assert counts["sql-count"] == 4

    assert {1, _} =
             Repo.update_all(from(f in StatsPublicationFence, where: f.target_ref == ^article.id),
               set: [repair_required: true]
             )

    for filter <- [zero, %{"not" => threshold}, %{"or" => [threshold, zero]}] do
      assert {:error, :source_unavailable} = Search.run(query("article", filter), ctx, nil)

      assert {:ok, [%{resource: :artiment, error: :source_unavailable}]} =
               Search.suggest(query("article", filter), ctx)
    end

    assert {:ok, %{total_count: 2}} =
             Search.run(query("article", leaf("state", "published")), ctx, nil)
  end

  test "票数门槛先于分页，游标与建议按授权后的顺序交付", %{ctx: ctx} do
    fixtures =
      for _ <- 1..4 do
        {community, article, _, _} = mock_article(:post)
        {community.ref, article}
      end

    ranked = Enum.sort_by(fixtures, fn {_, article} -> article.id end, :desc)

    for {{_, article}, votes} <- Enum.zip(ranked, [11, 9, 30, 10]) do
      put_votes(article, votes)
    end

    [{_, a}, {_, _b}, {_, c}, {_, d}] = ranked
    {a_id, c_id, d_id} = {a.id, c.id, d.id}
    ctx = %{ctx | communities: Enum.map(ranked, &elem(&1, 0)), suggest_limit: 2}
    input = query("article", leaf("upvotes", 10, "gte"))

    assert {{:ok, %{total_count: 3, entries: [%{id: ^a_id}, %{id: ^c_id}]}}, offset} =
             SqlCapture.capture(a_id, "threshold offset", fn ->
               Search.run(input, ctx, %{offset: %{page: 1, size: 2}})
             end)

    config = %{Config.default() | api: :cursor, default_size: 2, revision: 12}
    list = %{ctx | entry: {:list, config}}

    assert {{:ok,
             %{entries: [%{id: ^a_id}, %{id: ^c_id}], has_next_page: true, end_cursor: cursor}},
            first} =
             SqlCapture.capture(a_id, "threshold cursor", fn -> Search.run(input, list, nil) end)

    assert {{:ok, %{entries: [%{id: ^d_id}], has_next_page: false}}, next} =
             SqlCapture.capture(a_id, "threshold next cursor", fn ->
               Search.run(input, list, %{cursor: %{after: cursor, config_revision: 12}})
             end)

    assert {{:ok, [%{hits: [%{id: ^a_id}, %{id: ^c_id}]}]}, suggest} =
             SqlCapture.capture(a_id, "threshold suggest", fn -> Search.suggest(input, ctx) end)

    for sample <- [offset, first, next, suggest] do
      counts = SqlCapture.counts(sample.queries)
      IO.inspect({counts["sql-count"], counts["query-us"]}, label: sample.operation)
    end
  end

  defp put_votes(article, count) do
    ids = Enum.to_list(1..count)
    now = DateTime.utc_now(:second)

    rows =
      from(a in Article,
        where: a.id == ^article.id,
        select: %{
          article_id: a.id,
          target_type: "article",
          type: "upvote",
          emotion: "fixed",
          user_ids: RoaringBitmap.merge(nil, type(^ids, {:array, :integer})),
          count: type(^count, :integer),
          revision: 1,
          published_at: type(^now, :utc_datetime)
        }
      )

    assert {1, _} = Repo.insert_all(ReactionStats, rows)

    Repo.insert!(%StatsPublicationFence{
      target_type: "article",
      target_ref: article.id,
      type: "upvote",
      emotion: "fixed",
      latest_revision: 1
    })
  end

  defp query(type, filter, thread \\ "post") do
    branch = %{
      "resource" => "artiment",
      "filter" => %{"and" => [leaf("type", type), leaf("thread", thread), filter]}
    }

    %{"version" => 1, "sources" => [branch]}
  end

  defp leaf(field, value, op \\ "eq"), do: %{"field" => field, "op" => op, "value" => value}
end
