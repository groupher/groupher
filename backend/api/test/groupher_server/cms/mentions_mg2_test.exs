defmodule GroupherServer.Test.CMS.MentionsMG2Test do
  @moduledoc "真实发布与单跳读取的隔离验收。"
  use GroupherServer.TestMate, async: false

  alias CMS.Articles.{BindingInstances, BindingTrashPersist}
  alias CMS.Mentions
  alias CMS.Model.{ArticlePublic, ArticleSnapshot}

  setup do
    {community, target, attrs, author} = mock_article(:post)
    binding = Repo.get_by!(ArticleBinding, article_id: target.id, community_id: community.id)
    register_fixture(binding)
    {:ok, user} = db_insert(:user)
    node = %{"type" => "mention", "key" => "post:#{target.id}"}
    person = %{"type" => "mention", "key" => "user:#{user.login}"}
    link = %{"type" => "a", "url" => "https://example.org/path"}
    text = %{"text" => "Visible content with multiple references"}
    json = Jason.encode!([%{"type" => "p", "children" => [text, node, node, person, link]}])
    attrs = attrs |> Map.delete(:body) |> Map.put(:body_bag, mock_body_bag(json))
    {:ok, community: community, target: target, binding: binding, author: author, attrs: attrs}
  end

  test "审核限制撤销来源权限，反查不披露受限边", ctx do
    assert_revocation(ctx, :source)
  end

  test "审核限制撤销目标权限，正查不披露受限边", ctx do
    assert_revocation(ctx, :target)
  end

  test "双向边各保留一次，排除自引用和用户、外链，游标不能跨方向", ctx do
    source = publish(ctx)
    capture(source, ctx.community)
    target = {:article, ctx.target.id}
    focus = {:article, source.id}

    public = Repo.get!(ArticlePublic, ctx.target.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id) |> Repo.preload(:body)

    assert {:ok, %{written_references: written}} =
             CMS.FrontDesk.project(
               [
                 %{"type" => "mention", "key" => "post:#{source.id}"},
                 %{"type" => "mention", "key" => "post:#{ctx.target.id}"}
               ],
               [:written_references]
             )

    assert {:ok, _} =
             Repo.transact_result(fn ->
               with {:ok, scope} <- CMS.Mentions.Query.active_scope(ctx.binding),
                    {:ok, selection} <-
                      Mentions.project_article(public, snapshot, scope, Ecto.UUID.generate()) do
                 Mentions.capture_in_transaction(%{selection | written_references: written})
               end
             end)

    assert {:ok, %{entries: [incoming]}} = Mentions.mentioned_by(ctx.community.slug, focus)

    assert {:ok, %{entries: edges, next_cursor: nil}} =
             Mentions.mentions_graph(ctx.community.slug, target)

    assert length(edges) == 2
    assert incoming in edges
    assert Enum.any?(edges, &(&1.source == incoming.target and &1.target == incoming.source))

    assert {:ok, %{next_cursor: cursor}} =
             Mentions.mentions_graph(ctx.community.slug, focus, first: 1)

    assert is_binary(cursor)

    assert {:error, :invalid_mention_cursor} =
             Mentions.mentioned_by(ctx.community.slug, focus, after: cursor)

    assert {:error, :invalid_mention_cursor} =
             Mentions.mentions_graph(ctx.community.slug, target, after: cursor)
  end

  test "单跳只取文章和评论，隐藏父级后拒绝深链和反查", ctx do
    source = publish(ctx)
    binding = Repo.get_by!(ArticleBinding, article_id: source.id, community_id: ctx.community.id)
    focus = {:article, source.id}
    target = {:article, ctx.target.id}
    capture(source, ctx.community)

    assert {:ok, %{entries: [edge]}} =
             sample(:graph, fn ->
               Mentions.mentions_graph(ctx.community.slug, focus)
             end)

    assert edge.occurrences_count == 2

    assert {:ok, %{entries: [^edge]}} =
             sample(:reverse, fn ->
               Mentions.mentioned_by(ctx.community.slug, target)
             end)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               ctx.community,
               :post,
               binding.inner_id,
               mock_body_bag(
                 Jason.encode!([
                   %{"text" => "See the other post"},
                   %{"type" => "mention", "key" => "post:#{ctx.target.id}"}
                 ])
               ),
               ctx.author,
               Ecto.UUID.generate()
             )

    assert {:ok, current} = CMS.Comments.Persist.preload_full_body(comment)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               Mentions.capture_comment_in_transaction(current, binding, Ecto.UUID.generate())
             end)

    assert {:ok, %{entries: [first], next_cursor: cursor}} =
             Mentions.mentions_graph(ctx.community.slug, target, first: 1)

    assert is_binary(cursor)

    assert {:ok, %{entries: [second], next_cursor: nil}} =
             Mentions.mentions_graph(ctx.community.slug, target, after: cursor)

    assert edge in [first, second]
    assert [comment_edge] = Enum.filter([first, second], &(&1.source.type == :comment))
    assert comment_edge.source.url == edge.source.url <> "#comment-#{comment.inner_id}"

    path = %{
      article: %{community: ctx.community.slug, thread: :post, inner_id: binding.inner_id},
      inner_id: comment.inner_id
    }

    assert {:ok, _} = CMS.FrontDesk.comment(path)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               BindingTrashPersist.hide(Repo.get!(Article, source.id), ctx.community, ctx.author)
             end)

    assert {:error, _} = CMS.FrontDesk.comment(path)

    assert {:error, :mention_focus_unavailable} =
             Mentions.mentions_graph(ctx.community.slug, {:comment, comment.id})

    assert {:ok, %{entries: []}} = Mentions.mentioned_by(ctx.community.slug, target)

    assert {:ok, %{entries: []}} =
             Mentions.mentions_graph(ctx.community.slug, target, after: cursor)
  end

  defp assert_revocation(ctx, side) do
    source = publish(ctx)
    capture(source, ctx.community)
    from = {:article, source.id}
    to = {:article, ctx.target.id}
    assert {:ok, %{entries: [_]}} = Mentions.mentions_graph(ctx.community.slug, from)

    {blocked, visible} = if side == :source, do: {from, to}, else: {to, from}

    Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: elem(blocked, 1),
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:error, :mention_focus_unavailable} =
             Mentions.mentions_graph(ctx.community.slug, blocked)

    assert {:ok, %{entries: []}} =
             Mentions.mentions_graph(ctx.community.slug, visible)
  end

  defp capture(source, community) do
    binding = Repo.get_by!(ArticleBinding, article_id: source.id, community_id: community.id)
    register_fixture(binding)
    public = Repo.get!(ArticlePublic, source.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id) |> Repo.preload(:body)

    assert {:ok, _} =
             Repo.transact_result(fn ->
               Mentions.capture_article_in_transaction(
                 public,
                 snapshot,
                 binding,
                 Ecto.UUID.generate()
               )
             end)
  end

  defp register_fixture(binding) do
    assert {:ok, _} =
             Repo.transact_result(fn ->
               case BindingInstances.resolve_active_scopes_in_transaction([binding]) do
                 {:ok, [current]} ->
                   {:ok, current}

                 {:error, :binding_instance_unverified} ->
                   BindingInstances.open_in_transaction(binding, Ecto.UUID.generate())

                 {:error, _} = error ->
                   error
               end
             end)
  end

  defp publish(ctx) do
    assert {:ok, %{article: source}} =
             sample(:publish, fn ->
               CMS.Articles.create_and_publish_article(
                 ctx.community,
                 :post,
                 ctx.attrs,
                 ctx.author,
                 command_id: Ecto.UUID.generate()
               )
             end)

    source
  end

  defp sample(stage, fun) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :telemetry.attach(id, event, &__MODULE__.record/4, {self(), id})

    try do
      {elapsed, result} = :timer.tc(fun)
      IO.inspect({stage, count(id, 0), elapsed}, label: "MG1 SQL / μs")
      result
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
