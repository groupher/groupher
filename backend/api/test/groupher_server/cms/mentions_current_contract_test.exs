defmodule GroupherServer.Test.CMS.MentionsCurrentContractTest do
  @moduledoc "Current Mention relationships without version facts."
  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}
  alias CMS.ArtimentMentions.Capture
  alias CMS.Model.Mentions.{Edge, Endpoint, Relation}
  alias CMS.Model.{ArticleBinding, ArticleLifecycle}

  test "a plain Post Comment is queryable before its first incoming edge" do
    {community, post, _, author} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(post, community),
               mock_comment("plain"),
               author,
               Ecto.UUID.generate()
             )

    refute Repo.get_by(Relation, target_comment_id: comment.id)

    focus = %{
      type: :comment,
      article_inner_id: article_inner_id(post, community),
      comment_inner_id: comment.inner_id
    }

    assert {:ok, %{nodes: [%{status: :readable}], edges: []}} =
             CMS.mention_page(community.slug, :graph, focus, nil, 20)

    assert {:ok, %{article: source}} =
             publish(community, author, comment_reference(community, post, comment))

    edge = Repo.get_by!(Relation, target_comment_id: comment.id)
    assert edge.target_parent_id == post.id
    assert edge.source_article_id == source.id
    assert {:ok, %{edges: [%{id: id}]}} = CMS.mention_page(community.slug, :graph, focus, nil, 20)
    assert id == edge.id
  end

  test "the first incoming edge uses the parent binding without creating old endpoints" do
    {community, post, _, author} = mock_article(:post)

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               article_inner_id(post, community),
               mock_comment("plain"),
               author,
               Ecto.UUID.generate()
             )

    refute Repo.get_by(Endpoint, type: :post, article_id: post.id)

    assert {:ok, %{article: source}} =
             publish(community, author, comment_reference(community, post, comment))

    edge = Repo.get_by!(Relation, source_article_id: source.id)
    assert edge.target_comment_id == comment.id
    assert edge.target_parent_id == post.id
    assert is_integer(edge.target_binding_ref)
    refute Repo.get_by(Endpoint, type: :post, article_id: post.id)
    refute Repo.get_by(Endpoint, type: :comment, comment_id: comment.id)
  end

  test "two Plate mentions of one target form one edge with count two" do
    {community, source, _, author} = mock_article(:post)
    {_, target, _, _} = mock_article(:blog, community, author)
    now = DateTime.utc_now(:second)

    assert {:ok, %{edge_count: 1}} =
             capture(source, community, mention_ast(:blog, target.id, 2), now)

    edge = Repo.one!(from(edge in Edge, where: edge.target_type == :blog))
    assert edge.occurrences_count == 2
    assert edge.mentioned_at == now
  end

  test "retained edges keep mentioned_at; removed then readded edges get a new time" do
    {community, source, _, author} = mock_article(:post)
    {_, target, _, _} = mock_article(:blog, community, author)
    first_at = DateTime.utc_now(:second)
    second_at = DateTime.add(first_at, 60, :second)
    third_at = DateTime.add(first_at, 120, :second)
    ast = mention_ast(:blog, target.id, 1)

    assert {:ok, _} = capture(source, community, ast, first_at)
    first = edge_for(source)
    assert {:ok, _} = capture(source, community, ast, second_at)
    retained = edge_for(source)
    assert retained.id == first.id
    assert retained.mentioned_at == first_at

    assert {:ok, _} = capture(source, community, [], second_at)

    refute Repo.exists?(
             from(edge in Edge,
               where: edge.source_endpoint_id == ^first.source_endpoint_id
             )
           )

    assert {:ok, _} = capture(source, community, ast, third_at)
    readded = edge_for(source)
    assert readded.mentioned_at == third_at
    assert readded.id != first.id
  end

  test "无公开编号的草稿不能用内部 ID 作为图焦点" do
    {community, target, _, _} = mock_article(:blog)

    Repo.update_all(from(binding in ArticleBinding, where: binding.article_id == ^target.id),
      set: [inner_id: nil]
    )

    Repo.update_all(from(state in ArticleLifecycle, where: state.article_id == ^target.id),
      set: [state: :draft]
    )

    assert {:error, _} =
             CMS.mention_page(
               community.slug,
               :graph,
               %{type: :blog, article_id: target.id},
               nil,
               20
             )
  end

  test "hiding a source preserves its outgoing edges" do
    {community, source, _, author} = mock_article(:post)
    {_, target, _, _} = mock_article(:blog, community, author)

    assert {:ok, _} =
             capture(
               source,
               community,
               mention_ast(:blog, target.id, 1),
               DateTime.utc_now(:second)
             )

    endpoint = Repo.get_by!(Endpoint, type: :post, article_id: source.id)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               CMS.ArtimentMentions.hide_source(%{type: :post, article_id: source.id})
             end)

    assert Repo.exists?(from(edge in Edge, where: edge.source_endpoint_id == ^endpoint.id))
  end

  test "permanent deletion clears both directions of an endpoint" do
    {community, source, _, author} = mock_article(:post)
    {_, target, _, _} = mock_article(:blog, community, author)

    assert {:ok, _} =
             capture(
               source,
               community,
               mention_ast(:blog, target.id, 1),
               DateTime.utc_now(:second)
             )

    assert {:ok, _} =
             capture(
               target,
               community,
               mention_ast(:post, source.id, 1),
               DateTime.utc_now(:second)
             )

    endpoint = Repo.get_by!(Endpoint, type: :post, article_id: source.id)

    assert {:ok, {:ok, :pass}} =
             Repo.transaction(fn ->
               CMS.ArtimentMentions.mark_deleted(%{type: :post, article_id: source.id})
             end)

    refute Repo.exists?(
             from(edge in Edge,
               where:
                 edge.source_endpoint_id == ^endpoint.id or
                   edge.target_endpoint_id == ^endpoint.id
             )
           )
  end

  test "transaction rollback does not leave current edges" do
    {community, _, _, author} = mock_article(:post)
    {_, target, _, _} = mock_article(:blog, community, author)

    assert {:error, {:deliberate_rollback, id}} =
             Repo.transact_result(fn ->
               assert {:ok, %{article: source}} =
                        publish(community, author, mention_ast(:blog, target.id, 1))

               assert Repo.get_by!(Relation, source_article_id: source.id).target_article_id ==
                        target.id

               {:error, {:deliberate_rollback, source.id}}
             end)

    refute Repo.get_by(Relation, source_article_id: id)
  end

  defp publish(community, author, children) do
    body = mock_body_bag(Jason.encode!([%{"type" => "p", "children" => children}]))

    CMS.Articles.create_and_publish_article(
      community,
      :blog,
      %{title: "Current mention edge", digest: "Current edge", body_bag: body},
      author,
      command_id: Ecto.UUID.generate()
    )
  end

  defp comment_reference(community, post, comment) do
    path =
      "/#{community.slug}/post/#{article_inner_id(post, community)}#comment-#{comment.inner_id}"

    [%{"type" => "a", "url" => path, "children" => [%{"text" => "Comment"}]}]
  end

  defp capture(source, community, ast, now) do
    identity = %{type: source.thread, article_id: source.id}

    case Repo.transaction(fn ->
           Capture.execute(
             identity,
             selected(community, ast, now),
             Ecto.UUID.generate()
           )
         end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp selected(community, ast, now) do
    %{
      published_revision_identity: Ecto.UUID.generate(),
      ast: ast,
      community_id: community.id,
      mentioned_at: now
    }
  end

  defp edge_for(source) do
    endpoint = Repo.get_by!(Endpoint, type: source.thread, article_id: source.id)
    Repo.one!(from(edge in Edge, where: edge.source_endpoint_id == ^endpoint.id))
  end

  defp mention_ast(type, id, count) do
    Enum.map(1..count, fn index ->
      %{
        "type" => "mention",
        "key" => "#{type}:#{id}",
        "value" => "target-#{index}",
        "children" => [%{"text" => "target"}]
      }
    end)
  end
end
