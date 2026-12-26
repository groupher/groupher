defmodule GroupherServer.Test.CMS.MentionsCommentScopeTest do
  @moduledoc "稳定评论引用的原社区与显式路径隔离。"
  use GroupherServer.TestMate, async: false

  alias CMS.Articles.{BindingInstances, BindingTrashPersist}
  alias CMS.ArtimentMentions.Capture
  alias CMS.Mentions
  alias CMS.Model.{ArticlePublic, ArticleSnapshot}

  setup do
    {x, parent, _, author} = mock_article(:post)
    {:ok, y} = mock_community(author)
    {_, source, _, _} = mock_article(:post, y, author)
    assert x.id < y.id
    assert {:ok, _} = CMS.Articles.mirror(y, parent.id, [], author, x, Ecto.UUID.generate())
    x_binding = fixture_binding(parent, x)
    y_binding = fixture_binding(parent, y)
    source_binding = fixture_binding(source, y)
    comment = create_comment(x, x_binding.binding, author)
    public = Repo.get!(ArticlePublic, source.id)
    snapshot = Repo.get!(ArticleSnapshot, public.snapshot_id) |> Repo.preload(:body)

    {:ok, selection} =
      Mentions.project_article(public, snapshot, source_binding, Ecto.UUID.generate())

    {:ok,
     x: x,
     y: y,
     parent: parent,
     author: author,
     source: source,
     selection: selection,
     comment: comment,
     x_binding: x_binding,
     y_binding: y_binding}
  end

  test "Y 的稳定引用不随 X 的解绑与重建漂移，显式 X 路径仍用 X", ctx do
    stable = comment_node(ctx.comment)

    path = explicit_path(ctx)

    assert {:ok, %{current: rows}} = capture(ctx, [stable, stable, path])
    assert length(rows) == 2
    assert [stable_row] = Enum.filter(rows, &(&1.occurrences_count == 2))
    assert [path_row] = Enum.filter(rows, &(&1.occurrences_count == 1))
    assert stable_row.target_binding_ref == ctx.y_binding.instance_id
    assert path_row.target_binding_ref == ctx.x_binding.instance_id
    assert {:ok, %{entries: [edge]}} = Mentions.mentions(ctx.y.slug, {:article, ctx.source.id})
    assert edge.id == stable_row.id

    assert edge.target.url ==
             "/#{ctx.y.slug}/post/#{ctx.y_binding.binding.inner_id}#comment-#{ctx.comment.inner_id}"

    assert {:ok, %{entries: [^edge]}} =
             Mentions.mentioned_by(ctx.y.slug, {:comment, ctx.comment.id})

    assert {:ok, %{current: [kept]}} = capture(ctx, [stable])
    assert kept.id == stable_row.id

    assert {:ok, :done} =
             CMS.Articles.unmirror(ctx.x, ctx.parent.id, ctx.author, Ecto.UUID.generate())

    assert {:ok, %{current: [^kept]}} = capture(ctx, [stable])

    assert {:ok, _} =
             CMS.Articles.mirror(
               ctx.x,
               ctx.parent.id,
               [],
               ctx.author,
               ctx.y,
               Ecto.UUID.generate()
             )

    assert {:ok, %{current: [^kept]}} = capture(ctx, [stable])
  end

  test "Y 失权时稳定评论不得退回 X，显式路径仍按 X 核验", ctx do
    stable = comment_node(ctx.comment)
    assert {:ok, %{current: [row]}} = capture(ctx, [stable])

    assert {:ok, _} =
             Repo.transact_result(fn ->
               BindingTrashPersist.hide(Repo.get!(Article, ctx.parent.id), ctx.y, ctx.author)
             end)

    assert {:ok, []} = Capture.target_mentions(written([stable]), ctx.y.id)
    assert {:ok, []} = Capture.target_mentions(written([stable]), nil)

    assert {:ok, [%{parent_article: %{community_id: explicit}}]} =
             Capture.target_mentions(written([stable, explicit_path(ctx)]), ctx.y.id)

    assert explicit == ctx.x.id
    assert {:error, :unconfirmed_mention_target} = capture(ctx, [stable])
    assert {:ok, %{entries: []}} = Mentions.mentions(ctx.y.slug, {:article, ctx.source.id})

    assert {:error, :mention_focus_unavailable} =
             Mentions.mentioned_by(ctx.y.slug, {:comment, ctx.comment.id})

    assert {:ok, [%{parent_article: %{community_id: id}}]} =
             Capture.target_mentions(written([stable]), ctx.x.id)

    assert id == ctx.x.id

    assert Repo.get!(CMS.Model.Mentions.Relation, row.id).target_binding_ref ==
             ctx.y_binding.instance_id
  end

  test "同批多个稳定评论共用 Gate 与父级读取", ctx do
    second = create_comment(ctx.x, ctx.x_binding.binding, ctx.author)
    one = written([comment_node(ctx.comment)])
    two = written([comment_node(ctx.comment), comment_node(second)])
    {first, single} = sample(one, ctx.y.id)
    {both, batch} = sample(two, ctx.y.id)
    assert length(first) == 1 and length(both) == 2
    assert Enum.all?(both, &(&1.parent_article.community_id == ctx.y.id))
    assert batch == single and batch > 0
  end

  defp fixture_binding(article, community) do
    binding = Repo.get_by!(ArticleBinding, article_id: article.id, community_id: community.id)

    assert {:ok, current} =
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

    %{binding: binding, instance_id: current.id}
  end

  defp create_comment(community, binding, author) do
    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               binding.inner_id,
               mock_comment("target comment"),
               author,
               Ecto.UUID.generate()
             )

    comment
  end

  defp explicit_path(ctx) do
    %{
      "type" => "a",
      "url" =>
        "/#{ctx.x.slug}/post/#{ctx.x_binding.binding.inner_id}#comment-#{ctx.comment.inner_id}"
    }
  end

  defp comment_node(comment), do: %{"type" => "mention", "key" => "comment:#{comment.id}"}

  defp written(nodes) do
    assert {:ok, %{written_references: refs}} =
             CMS.FrontDesk.project(nodes, [:written_references])

    refs
  end

  defp capture(ctx, nodes) do
    selection = %{ctx.selection | written_references: written(nodes)}
    Repo.transact_result(fn -> Mentions.capture_in_transaction(selection) end)
  end

  defp sample(refs, community_id) do
    id = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :telemetry.attach(id, event, &__MODULE__.record/4, {self(), id})

    try do
      {elapsed, {:ok, targets}} = :timer.tc(fn -> Capture.target_mentions(refs, community_id) end)
      count = count(id, 0)
      IO.inspect({length(refs), count, elapsed}, label: "comment target SQL / μs")
      {targets, count}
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
