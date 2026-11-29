defmodule GroupherServer.Test.Query.CMS.Comments.CommentBodySqlTest do
  @moduledoc "Verifies Comment body reads are shared across GraphQL fields."

  use GroupherServer.TestMate, async: false

  alias GroupherServerWeb.Schema

  @one_comment """
  query CommentBody($comment: CommentPathInput!) {
    oneComment(comment: $comment) {
      innerId
      body { html }
      bodyVersion
    }
  }
  """

  @reconcile """
  query ReconcileBody($article: ArticlePathInput!, $commentInnerIds: [ID!]!) {
    commentReconcileStates(article: $article, commentInnerIds: $commentInnerIds) {
      entries {
        commentInnerId
        comment {
          innerId
          body { html }
          bodyVersion
        }
      }
    }
  }
  """

  test "oneComment reads the body once for body and bodyVersion" do
    {community, post, _, user} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment("one comment body"),
        user,
        Ecto.UUID.generate()
      )

    variables = %{"comment" => comment_input(community, post, comment)}

    {result, body_queries} =
      capture_comment_body_queries(fn ->
        Absinthe.run(@one_comment, Schema, variables: variables, context: %{})
      end)

    assert {:ok, %{data: %{"oneComment" => %{"body" => %{"html" => html}, "bodyVersion" => 1}}}} =
             result

    assert html =~ "one comment body"
    assert body_queries == 1
  end

  test "commentReconcileStates batches body reads for every requested comment" do
    {community, post, _, user} = mock_article(:post)

    comments =
      for index <- 1..2 do
        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :post,
            article_inner_id(post, community),
            mock_comment("reconcile body #{index}"),
            user,
            Ecto.UUID.generate()
          )

        comment
      end

    variables = %{
      "article" => article_input(community, post),
      "commentInnerIds" => Enum.map(comments, &Integer.to_string(&1.inner_id))
    }

    {result, body_queries} =
      capture_comment_body_queries(fn ->
        Absinthe.run(@reconcile, Schema, variables: variables, context: %{})
      end)

    assert {:ok, %{data: %{"commentReconcileStates" => %{"entries" => entries}}}} = result
    assert length(entries) == 2
    assert Enum.all?(entries, &(&1["comment"]["bodyVersion"] == 1))
    assert body_queries == 1
  end

  test "missing body keeps the existing GraphQL error contract" do
    {community, post, _, user} = mock_article(:post)

    {:ok, comment} =
      CMS.Comments.create_comment(
        community,
        :post,
        article_inner_id(post, community),
        mock_comment("deleted body"),
        user,
        Ecto.UUID.generate()
      )

    Repo.delete!(Repo.get_by!(CMS.Model.CommentBody, comment_id: comment.id))

    variables = %{"comment" => comment_input(community, post, comment)}

    assert {:ok, %{errors: errors}} =
             Absinthe.run(@one_comment, Schema, variables: variables, context: %{})

    assert Enum.any?(errors, &(&1.message =~ "comment body not found"))
  end

  defp comment_input(community, post, comment) do
    %{
      "article" => article_input(community, post),
      "innerId" => Integer.to_string(comment.inner_id)
    }
  end

  defp article_input(community, post) do
    %{
      "community" => community.slug,
      "innerId" => Integer.to_string(article_inner_id(post, community)),
      "thread" => "POST"
    }
  end

  defp capture_comment_body_queries(fun) do
    ref = make_ref()
    handler = {__MODULE__, ref}
    event = Repo.config() |> Keyword.fetch!(:telemetry_prefix) |> Kernel.++([:query])

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn _event, _measurements, metadata, {pid, query_ref} ->
          send(pid, {query_ref, metadata.query})
        end,
        {self(), ref}
      )

    try do
      result = fun.()
      {result, count_body_queries(ref, 0)}
    after
      :telemetry.detach(handler)
    end
  end

  defp count_body_queries(ref, count) do
    receive do
      {^ref, query} ->
        count_body_queries(
          ref,
          count + if(String.contains?(query, "comment_bodies"), do: 1, else: 0)
        )
    after
      0 -> count
    end
  end
end
