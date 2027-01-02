defmodule GroupherServer.Test.CMS.MentionsGraphQueryTest do
  @moduledoc "公开焦点、权限与单跳边界。"

  use GroupherServer.TestMate, async: false
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.BindingInstances
  alias CMS.Mentions
  alias CMS.Model.{ArticlePublic, ArticleSnapshot}

  test "没有关系的可读焦点独立返回，未知焦点拒绝" do
    {community, source, _, _} = mock_article(:post)
    scope(source, community)
    focus = %{type: :post, article_inner_id: source.inner_id}

    assert {:ok, %{nodes: [%{status: :readable}], edges: [], end_cursor: nil}} =
             CMS.mention_page(community.slug, :graph, focus, nil, 20)

    assert {:error, _} =
             CMS.mention_page(
               community.slug,
               :graph,
               %{focus | article_inner_id: 999_999},
               nil,
               20
             )
  end

  test "相邻资源之间的关系不进入焦点的单跳页" do
    {community, source, _, author} = mock_article(:post)
    {_, first, _, _} = mock_article(:blog, community, author)
    {_, second, _, _} = mock_article(:blog, community, author)
    scope(first, community)
    scope(second, community)
    capture(source, community, [first, second])
    capture(first, community, [second])
    focus = %{type: :post, article_inner_id: source.inner_id}

    assert {:ok, %{nodes: nodes, edges: edges}} =
             CMS.mention_page(community.slug, :graph, focus, nil, 20)

    assert length(nodes) == 3
    assert length(edges) == 2
    assert Enum.all?(edges, &(&1.from == "/#{community.slug}/post/#{source.inner_id}"))
  end

  test "不存在的评论不可作为焦点，发布不会为它写入悬空边" do
    {community, article, _, author} = mock_article(:post)
    parent_number = article_inner_id(article, community)
    focus = %{type: :post, article_inner_id: parent_number}
    missing = Map.merge(focus, %{type: :comment, comment_inner_id: 999_999})

    assert {:error, _} = CMS.mention_page(community.slug, :graph, missing, nil, 20)

    url = "/#{community.slug}/post/#{parent_number}#comment-999999"
    link = %{"type" => "a", "url" => url, "children" => [%{"text" => "Missing comment"}]}
    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => [link]}]))

    assert {:error, :unconfirmed_mention_target} =
             CMS.Articles.create_and_publish_article(
               community,
               :blog,
               %{title: "Missing comment reference", digest: "Missing comment", body_bag: body},
               author,
               command_id: Ecto.UUID.generate()
             )

    assert {:ok, %{edges: []}} = CMS.mention_page(community.slug, :graph, focus, nil, 20)
  end

  test "两处相同引用保留计数，重复读取不扩展关系" do
    {community, source, _, author} = mock_article(:post)
    {_, target, _, _} = mock_article(:blog, community, author)
    scope(target, community)
    capture(source, community, [target, target])
    focus = %{type: :post, article_inner_id: source.inner_id}

    assert {:ok, %{edges: [%{occurrences_count: 2} = edge]}} =
             CMS.mention_page(community.slug, :graph, focus, nil, 20)

    assert {:ok, %{edges: [^edge]}} = CMS.mention_page(community.slug, :graph, focus, nil, 20)
  end

  test "restricted Comment status keeps a locator without exposing its body digest" do
    {community, article, _attrs, author} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(article, community),
               mock_comment("private digest text"),
               author,
               Ecto.UUID.generate()
             )

    Repo.update_all(
      from(state in CMS.Model.CommentLifecycle, where: state.comment_id == ^comment.id),
      set: [state: :deleted]
    )

    assert {:ok, status} =
             CMS.Artiment.Status.read(community.slug, %{
               type: :comment,
               article_id: article.id,
               comment_inner_id: comment.inner_id
             })

    assert status.status == :deleted
    assert status.title == "评论 ##{comment.inner_id}"
    assert status.url =~ "#comment-#{comment.inner_id}"
  end

  test "a cross-Community Doc Comment uses its parent's Community for URL and review scope" do
    {source_community, _, _attrs, _author} = mock_article(:post)
    {target_community, doc, _attrs, author} = mock_article(:doc)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               target_community,
               :doc,
               doc.inner_id,
               mock_comment("cross community private text"),
               author,
               Ecto.UUID.generate()
             )

    assert {:ok, selected} =
             CMS.FrontDesk.comment(%{
               article: %{community: target_community.slug, thread: :doc, inner_id: doc.inner_id},
               inner_id: comment.inner_id
             })

    assert selected.request_community_id == target_community.id

    ref = %{key: comment.id, type: :comment, comment_id: comment.id}

    assert {:ok, statuses} = CMS.Artiment.Status.batch_read(source_community, [ref])
    assert statuses[comment.id].status == :readable
    assert statuses[comment.id].url =~ "/#{target_community.slug}/doc/"

    %CMS.Model.CommentReviewBlock{}
    |> CMS.Model.CommentReviewBlock.changeset(%{
      comment_id: comment.id,
      community_id: target_community.id,
      type: :manual_hold,
      source_ref: "cross-community-review",
      source: :human,
      applied_at: DateTime.utc_now(:second)
    })
    |> Repo.insert!()

    assert {:ok, restricted} = CMS.Artiment.Status.batch_read(source_community, [ref])
    assert restricted[comment.id].status == :unavailable
    refute String.contains?(restricted[comment.id].title, "private text")
  end

  defp scope(article, community) do
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    assert {:ok, [current]} =
             Repo.transact_result(fn ->
               BindingInstances.resolve_active_scopes_in_transaction([binding])
             end)

    %{binding: binding, instance_id: current.id}
  end

  defp capture(source, community, targets) do
    nodes = Enum.map(targets, &%{"type" => "mention", "key" => "blog:#{&1.id}"})

    assert {:ok, %{written_references: written}} =
             CMS.FrontDesk.project(nodes, [:written_references])

    public = Repo.get!(ArticlePublic, source.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id) |> Repo.preload(:body)

    assert {:ok, selected} =
             Mentions.project_article(
               public,
               snapshot,
               scope(source, community),
               Ecto.UUID.generate()
             )

    assert {:ok, _} =
             Repo.transact_result(fn ->
               Mentions.capture_in_transaction(%{selected | written_references: written})
             end)
  end
end
