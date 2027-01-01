defmodule GroupherServer.Test.Query.CMS.ArtimentMentions do
  @moduledoc "公开路径、单跳关系和普通评论读取的权限验收。"

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.BindingInstances
  alias CMS.Gate.Context.Scope.Article, as: ArticleScopeContext
  alias CMS.Mentions
  alias CMS.Model.{Article, ArticleReviewBlock}

  @map_query """
  query PagedMentionsGraph($community: String!, $focus: MentionsGraphLocatorInput!,
        $after: String, $first: Int) {
    mentionsGraph(community: $community, focus: $focus, after: $after, first: $first) {
      nodes { id type status title url canOpen locator { type articleInnerId commentInnerId } }
      edges { id from to occurrencesCount }
      hasNextPage endCursor
    }
  }
  """

  @comments_query """
  query MentionsGraphArticleComments($community: String!, $focus: MentionsGraphLocatorInput!,
        $after: String, $first: Int) {
    mentionsGraphArticleComments(community: $community, focus: $focus, after: $after, first: $first) {
      comments { type articleInnerId commentInnerId }
      hasNextPage endCursor
    }
  }
  """

  @incoming_query """
  query MentionedBy($community: String!, $target: MentionTargetInput!, $after: String) {
    mentionedBy(community: $community, target: $target, after: $after) {
      entries { id source { type title url } targetType occurrencesCount }
      hasNextPage endCursor
    }
  }
  """

  @outgoing_query """
  query Mentions($community: String!, $source: MentionsGraphLocatorInput!, $after: String) {
    mentions(community: $community, source: $source, after: $after) {
      entries { id source { url } targetType target { ... on MentionsGraphNode { url } } }
      hasNextPage endCursor
    }
  }
  """

  @comment_query """
  query OneComment($comment: CommentPathInput!) {
    oneComment(comment: $comment) { innerId body { html } }
  }
  """

  @artiment_status_query """
  query($community: String!, $locator: ArtimentStatusInput!) {
    artimentStatus(community: $community, locator: $locator) {
      type status title url
    }
  }
  """

  setup do
    {community, post, _attrs, user} = mock_article(:post)
    {_, blog, _, _} = mock_article(:blog, community, user)

    {:ok,
     %{guest_conn: simu_conn(:guest), community: community, post: post, blog: blog, user: user}}
  end

  test "a resource status page does not require a Mention edge or binding",
       %{guest_conn: guest_conn, community: community, post: post} do
    Repo.delete_all(
      from(binding in CMS.Model.ArticleBinding,
        where: binding.article_id == ^post.id
      )
    )

    locator = %{type: "POST", article_id: post.id}

    node =
      gq_query(guest_conn, @artiment_status_query, %{
        community: community.slug,
        locator: locator
      })

    assert node["status"] == "UNAVAILABLE"
    assert node["url"] == "/#{community.slug}/post/#{post.id}"
    assert is_binary(node["title"])

    Repo.update_all(
      from(lifecycle in CMS.Model.ArticleLifecycle,
        where: lifecycle.article_id == ^post.id
      ),
      set: [state: :deleted]
    )

    trash_node =
      gq_query(guest_conn, @artiment_status_query, %{
        community: community.slug,
        locator: locator
      })

    assert trash_node["status"] == "DELETED"

    Repo.update_all(
      from(lifecycle in CMS.Model.ArticleLifecycle,
        where: lifecycle.article_id == ^post.id
      ),
      set: [state: :destroy]
    )

    assert_raise ExUnit.AssertionError, ~r/returned errors/, fn ->
      gq_query(guest_conn, @artiment_status_query, %{
        community: community.slug,
        locator: locator
      })
    end
  end

  test "Doc status page uses the main resource path without any Mention edge",
       %{guest_conn: guest_conn, community: community, user: user} do
    {_, doc, _, _} = mock_article(:doc, community, user)

    node =
      gq_query(guest_conn, @artiment_status_query, %{
        community: community.slug,
        locator: %{type: "DOC", article_id: doc.id}
      })

    assert node["url"] =~ ~r{^/#{community.slug}/doc/[^/]+/[^/]+$}
    assert node["type"] == "DOC"
  end

  test "Comment status is readable by its parent stable ID without consulting graph edges",
       %{guest_conn: guest_conn, community: community, post: post, user: user} do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(post, community),
               mock_comment(),
               user,
               Ecto.UUID.generate()
             )

    node =
      gq_query(guest_conn, @artiment_status_query, %{
        community: community.slug,
        locator: %{
          type: "COMMENT",
          article_id: post.id,
          comment_inner_id: comment.inner_id
        }
      })

    assert node["type"] == "COMMENT"
    assert node["url"] =~ "#comment-#{comment.inner_id}"
    assert is_binary(node["title"])

    Repo.update_all(
      from(binding in CMS.Model.ArticleBinding,
        where: binding.article_id == ^post.id and binding.community_id == ^community.id
      ),
      set: [inner_id: nil]
    )

    stable_node =
      gq_query(guest_conn, @artiment_status_query, %{
        community: community.slug,
        locator: %{
          type: "COMMENT",
          article_id: post.id,
          comment_inner_id: comment.inner_id
        }
      })

    assert stable_node["url"] ==
             "/#{community.slug}/post/#{post.id}#comment-#{comment.inner_id}"
  end

  @tag :b2_independent
  test "正反向与一跳只返回授权定位，跨页插入和删除后按已返回边续查", ctx do
    focus = locator(ctx.post, ctx.community)
    target = locator(ctx.blog, ctx.community)
    first = create_source(ctx)
    second = create_source(ctx)
    vars = %{community: ctx.community.slug, focus: target, first: 1}
    page = sample(:graph, fn -> gq_query(ctx.guest_conn, @map_query, vars) end)
    assert page["hasNextPage"]
    assert [edge] = page["edges"]
    assert edge["occurrencesCount"] == 2
    assert length(page["nodes"]) == 2
    refute Jason.encode!(page) =~ ctx.blog.id
    assert Enum.all?(page["nodes"], &(&1["id"] == &1["url"]))
    assert Enum.all?(page["nodes"], &(&1["canOpen"] and &1["status"] == "READABLE"))
    assert Enum.map(page["nodes"], & &1["locator"]["articleInnerId"]) |> Enum.all?(&is_binary/1)
    source = if edge["id"] == first.row.id, do: first, else: second
    pending = if source.row.id == first.row.id, do: second, else: first

    incoming =
      sample(:reverse, fn ->
        gq_query(ctx.guest_conn, @incoming_query, %{
          community: ctx.community.slug,
          target: %{type: "BLOG", locator: target}
        })
      end)

    assert length(incoming["entries"]) == 2

    assert gq_query(simu_conn(:user, ctx.user), @map_query, vars) == page

    outgoing =
      gq_query(ctx.guest_conn, @outgoing_query, %{
        community: ctx.community.slug,
        source: locator(source.article, ctx.community)
      })

    assert [entry] = outgoing["entries"]
    assert entry["id"] == edge["id"]
    assert entry["target"]["url"] == edge["to"]
    cursor = page["endCursor"]

    assert query_error?(
             ctx.guest_conn,
             @map_query,
             %{vars | focus: focus} |> Map.put(:after, cursor)
           )

    assert query_error?(ctx.guest_conn, @incoming_query, %{
             community: ctx.community.slug,
             target: %{type: "BLOG", locator: target},
             after: cursor
           })

    assert {:ok, 1} =
             Repo.transact_result(fn ->
               Mentions.remove_in_transaction({:article, pending.article.id})
             end)

    assert gq_query(ctx.guest_conn, @map_query, Map.put(vars, :after, cursor))["edges"] == []
    next = create_source(ctx)
    fresh = gq_query(ctx.guest_conn, @map_query, %{vars | first: 20})

    assert MapSet.new(Enum.map(fresh["edges"], & &1["id"])) ==
             MapSet.new([next.row.id, source.row.id])
  end

  test "真实发布的 45 条关系跨多个批次分页且不重复", ctx do
    references = sample(:prepare_45_targets, fn -> published_blog_references(ctx, 45) end)

    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => references}]))

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(
               ctx.community,
               :post,
               %{title: "Many references", digest: "Fanout", body_bag: body},
               ctx.user,
               command_id: Ecto.UUID.generate()
             )

    focus = locator(article, ctx.community)

    for {query, args, field} <- [
          {@map_query, %{focus: focus, first: 20}, "edges"},
          {@outgoing_query, %{source: focus}, "entries"}
        ] do
      args = Map.put(args, :community, ctx.community.slug)
      first = gq_query(ctx.guest_conn, query, args)
      assert first["hasNextPage"]
      assert is_binary(first["endCursor"])
      second = gq_query(ctx.guest_conn, query, Map.put(args, :after, first["endCursor"]))
      assert second["hasNextPage"]
      assert is_binary(second["endCursor"])
      last = gq_query(ctx.guest_conn, query, Map.put(args, :after, second["endCursor"]))
      refute last["hasNextPage"]
      assert is_nil(last["endCursor"])
      assert Enum.map([first, second, last], &length(&1[field])) == [20, 20, 5]

      ids = Enum.flat_map([first, second, last], &Enum.map(&1[field], fn row -> row["id"] end))
      assert length(Enum.uniq(ids)) == 45
    end
  end

  test "无绑定、错误社区与审核限制不披露来源或目标", ctx do
    source = create_source(ctx)
    vars = %{community: ctx.community.slug, focus: locator(ctx.blog, ctx.community)}
    {:ok, other} = mock_community(ctx.user)
    assert query_error?(ctx.guest_conn, @map_query, %{vars | community: other.slug})

    assert query_error?(ctx.guest_conn, @map_query, %{
             vars
             | focus: %{type: "POST", articleInnerId: "999999"}
           })

    hold(source.article.id)
    assert gq_query(ctx.guest_conn, @map_query, vars)["edges"] == []
    assert gq_query(simu_conn(:user, ctx.user), @map_query, vars)["edges"] == []

    assert query_error?(ctx.guest_conn, @map_query, %{
             vars
             | focus: locator(source.article, ctx.community)
           })

    assert gq_query(ctx.guest_conn, @incoming_query, %{
             community: ctx.community.slug,
             target: %{type: "BLOG", locator: vars.focus}
           })["entries"] == []

    hold(ctx.blog.id)
    assert query_error?(ctx.guest_conn, @map_query, vars)
  end

  test "实际物理绑定缺失时，焦点与反查均不能使用另一社区的路径", ctx do
    source = create_source(ctx)
    target = locator(ctx.blog, ctx.community)
    focus = locator(source.article, ctx.community)
    {:ok, other} = mock_community(ctx.user)

    assert {:ok, _} =
             CMS.Articles.mirror(
               other,
               source.article.id,
               [],
               ctx.user,
               ctx.community,
               Ecto.UUID.generate()
             )

    assert {:ok, :done} =
             CMS.Articles.unmirror(
               ctx.community,
               source.article.id,
               ctx.user,
               Ecto.UUID.generate()
             )

    assert query_error?(ctx.guest_conn, @map_query, %{community: ctx.community.slug, focus: focus})

    page = gq_query(ctx.guest_conn, @map_query, %{community: ctx.community.slug, focus: target})
    assert page["edges"] == []
    assert length(page["nodes"]) == 1
  end

  test "评论选择器仅列出有可见关系的评论，深链不绕过父级权限", ctx do
    binding = scoped(ctx.post, ctx.community)
    scope = locator(ctx.post, ctx.community)
    plain = create_comment(ctx, binding, mock_comment("No references"))
    first = create_comment(ctx, binding, reference_body(ctx))
    second = create_comment(ctx, binding, reference_body(ctx))
    vars = %{community: ctx.community.slug, focus: scope, first: 1}
    page = sample(:selector, fn -> gq_query(ctx.guest_conn, @comments_query, vars) end)
    assert [%{"commentInnerId" => number} = comment_focus] = page["comments"]
    assert number == to_string(first.inner_id)
    assert page["hasNextPage"]
    cursor = page["endCursor"]
    assert is_binary(cursor)
    next = gq_query(ctx.guest_conn, @comments_query, Map.put(vars, :after, cursor))
    assert [%{"commentInnerId" => other}] = next["comments"]
    assert other == to_string(second.inner_id)
    refute other == to_string(plain.inner_id)
    assert query_error?(ctx.guest_conn, @map_query, Map.put(vars, :after, cursor))
    graph = gq_query(ctx.guest_conn, @map_query, %{vars | focus: comment_focus})
    assert [edge] = graph["edges"]
    assert edge["from"] =~ "#comment-#{first.inner_id}"

    path = %{
      article: %{community: ctx.community.slug, thread: "POST", innerId: binding.inner_id},
      innerId: first.inner_id
    }

    assert gq_query(ctx.guest_conn, @comment_query, %{comment: path})["innerId"] == number
    hold(ctx.post.id)
    assert query_error?(ctx.guest_conn, @comment_query, %{comment: path})
    assert query_error?(ctx.guest_conn, @map_query, %{vars | focus: comment_focus})
    assert query_error?(ctx.guest_conn, @comments_query, Map.put(vars, :after, cursor))
  end

  test "评论选择器跨可见性批次保留顺序、权限和游标", ctx do
    binding = scoped(ctx.post, ctx.community)
    target = create_comment(ctx, binding, mock_comment("Target"))
    path = "/#{ctx.community.slug}/post/#{binding.inner_id}#comment-#{target.inner_id}"
    link = %{"type" => "a", "url" => path, "children" => [%{"text" => "Target"}]}
    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [link, link]}]))
    sources = for _ <- 1..99, do: create_comment(ctx, binding, body)
    vars = %{community: ctx.community.slug, focus: locator(ctx.post, ctx.community), first: 20}
    read = &gq_query(ctx.guest_conn, @comments_query, &1)

    boundary = sample(:selector_100_endpoints, fn -> read.(vars) end)
    expected_first = [target | Enum.take(sources, 19)]

    assert Enum.map(boundary["comments"], & &1["commentInnerId"]) ==
             Enum.map(expected_first, &to_string(&1.inner_id))

    extra = create_comment(ctx, binding, body)
    over_limit = sample(:selector_101_endpoints, fn -> read.(vars) end)
    assert over_limit["comments"] == boundary["comments"]
    assert over_limit["hasNextPage"]
    assert is_binary(over_limit["endCursor"])

    [hidden | remaining] = sources
    assert {:ok, _} = CMS.Comments.delete_comment(hidden, ctx.user, Ecto.UUID.generate())
    expected = [target | remaining] ++ [extra]

    cursor =
      Enum.reduce(Enum.chunk_every(expected, 20), nil, fn comments, cursor ->
        result = read.(Map.put(vars, :after, cursor))

        assert Enum.map(result["comments"], & &1["commentInnerId"]) ==
                 Enum.map(comments, &to_string(&1.inner_id))

        more? = List.last(comments) != extra
        assert result["hasNextPage"] == more?
        assert is_binary(result["endCursor"]) == more?
        result["endCursor"]
      end)

    assert is_nil(cursor)

    graph_focus = %{vars.focus | type: "COMMENT"}
    graph_focus = Map.put(graph_focus, :commentInnerId, to_string(extra.inner_id))

    assert [%{"occurrencesCount" => 2}] =
             gq_query(ctx.guest_conn, @map_query, %{vars | focus: graph_focus})["edges"]
  end

  test "评论选择器分批核验超过上限的文章绑定", ctx do
    binding = scoped(ctx.post, ctx.community)

    references = sample(:prepare_100_targets, fn -> published_blog_references(ctx, 100) end)

    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => references}]))
    comment = create_comment(ctx, binding, body)
    vars = %{community: ctx.community.slug, focus: locator(ctx.post, ctx.community), first: 1}

    page =
      sample(:selector_101_article_bindings, fn ->
        gq_query(ctx.guest_conn, @comments_query, vars)
      end)

    assert [%{"commentInnerId" => number}] = page["comments"]
    assert number == to_string(comment.inner_id)
    refute page["hasNextPage"]
    assert is_nil(page["endCursor"])
  end

  defp published_blog_references(ctx, count) do
    ids =
      for _ <- 1..count do
        attrs = mock_attrs(:blog, %{community_id: ctx.community.id, author: %{user: ctx.user}})
        attrs = Map.put(attrs, :body_bag, mock_body_bag(attrs.body))

        assert {:ok, %{article: %{id: id, thread: :blog}}} =
                 CMS.Articles.create_and_publish_article(ctx.community, :blog, attrs, ctx.user,
                   command_id: Ecto.UUID.generate()
                 )

        id
      end

    assert length(Enum.uniq(ids)) == count

    assert {:ok, :verified} =
             Repo.transact_result(fn ->
               BindingInstances.verify_community_bindings_in_transaction(ctx.community.id, ids)
             end)

    visible =
      CMS.Gate.scope(Article, nil, :read, ArticleScopeContext.public(:blog))
      |> where(
        [article, gate_community: community],
        article.id in ^ids and community.id == ^ctx.community.id
      )
      |> select([article], article.id)
      |> Repo.all()

    assert MapSet.new(visible) == MapSet.new(ids)

    Enum.map(ids, fn id ->
      %{
        "type" => "mention",
        "key" => "blog:#{id}",
        "children" => [%{"text" => "Blog reference"}]
      }
    end)
  end

  defp hold(id) do
    Repo.insert!(%ArticleReviewBlock{
      article_id: id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })
  end

  defp locator(article, community) do
    %{
      type: article.thread |> to_string() |> String.upcase(),
      articleInnerId: to_string(article_inner_id(article, community))
    }
  end

  defp reference_body(ctx) do
    node = %{
      "type" => "mention",
      "key" => "blog:#{ctx.blog.id}",
      "children" => [%{"text" => "target"}]
    }

    mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [node, node]}]))
  end

  defp create_source(ctx) do
    scoped(ctx.blog, ctx.community)
    attrs = mock_attrs(:post, %{community_id: ctx.community.id, author: %{user: ctx.user}})
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, reference_body(ctx))

    assert {:ok, %{article: article}} =
             CMS.Articles.create_and_publish_article(ctx.community, :post, attrs, ctx.user,
               command_id: Ecto.UUID.generate()
             )

    row = Repo.get_by!(CMS.Model.Mentions.Relation, source_article_id: article.id)
    %{article: article, row: row}
  end

  defp create_comment(ctx, binding, body) do
    scoped(ctx.blog, ctx.community)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               body,
               ctx.user,
               Ecto.UUID.generate()
             )

    comment
  end

  defp scoped(article, community) do
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    assert {:ok, [_]} =
             Repo.transact_result(fn ->
               BindingInstances.resolve_active_scopes_in_transaction([binding])
             end)

    binding
  end

  defp sample(stage, fun) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :telemetry.attach(id, event, &__MODULE__.record/4, {self(), id})

    try do
      {elapsed, value} = :timer.tc(fun)
      IO.inspect({stage, count(id, 0), elapsed}, label: "MG2 SQL / μs")
      value
    after
      :telemetry.detach(id)
    end
  end

  def record(_, _, _, {pid, id}) do
    if self() == pid, do: send(pid, id)
  end

  defp count(id, count) do
    receive do
      ^id -> count(id, count + 1)
    after
      0 -> count
    end
  end
end
