defmodule GroupherServer.Test.Query.CMS.Comments.CommentBodySqlTest do
  @moduledoc "Verifies Comment body reads are shared across GraphQL fields."

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo}
  alias CMS.Model.CommentBody
  alias GroupherServerWeb.Schema

  # Body SQL regression baselines measured on the 2026-11-29 working tree
  # (base commit 4b3b92dd7): base 1, pinned 2, reply preview 3.

  @one_comment """
  query CommentBody($comment: CommentPathInput!) {
    oneComment(comment: $comment) {
      innerId
      body { html json }
      bodyVersion
    }
  }
  """

  @one_comment_body_only """
  query OneCommentBody($comment: CommentPathInput!) {
    oneComment(comment: $comment) {
      innerId
      body { html }
    }
  }
  """

  @one_comment_version_only """
  query OneCommentVersion($comment: CommentPathInput!) {
    oneComment(comment: $comment) {
      innerId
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
          body { html json }
          bodyVersion
        }
      }
    }
  }
  """

  @page_with_body """
  query CommentPageWithBody($article: ArticlePathInput!, $mode: CommentsMode!) {
    commentPage(article: $article, mode: $mode) {
      pinnedEntries { innerId body { html json } bodyVersion }
      entries {
        innerId
        body { html json }
        bodyVersion
        replies { innerId body { html json } bodyVersion }
      }
    }
  }
  """

  @page_without_body """
  query CommentPageWithoutBody($article: ArticlePathInput!, $mode: CommentsMode!) {
    commentPage(article: $article, mode: $mode) {
      pinnedEntries { innerId }
      entries {
        innerId
        replies { innerId }
      }
    }
  }
  """

  test "oneComment reads html, json and version once for both fields" do
    {community, post, _, user} = mock_article(:post)

    {:ok, comment} = create_comment(community, post, user, "one comment body")

    variables = %{"comment" => comment_input(community, post, comment)}
    body = Repo.get_by!(CommentBody, comment_id: comment.id)

    {result, body_queries} =
      capture_comment_body_queries(fn ->
        Absinthe.run(@one_comment, Schema, variables: variables, context: %{})
      end)

    assert {:ok,
            %{
              data: %{
                "oneComment" => %{
                  "innerId" => inner_id,
                  "body" => %{"html" => html, "json" => json},
                  "bodyVersion" => version
                }
              }
            }} = result

    assert inner_id == Integer.to_string(comment.inner_id)
    assert html == body.html
    assert json == body.json
    assert version == body.version
    assert body_queries == 1
  end

  test "commentReconcileStates maps each body once for every requested comment" do
    {community, post, _, user} = mock_article(:post)

    {:ok, first} = create_comment(community, post, user, "reconcile body first")
    {:ok, second} = create_comment(community, post, user, "reconcile body second")

    {:ok, _} =
      CMS.Comments.update_comment(
        second,
        mock_comment("reconcile body second v2"),
        1,
        user,
        Ecto.UUID.generate()
      )

    comments = [first, second]
    expected = Map.new(comments, &{&1.inner_id, Repo.get_by!(CommentBody, comment_id: &1.id)})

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

    for entry <- entries do
      inner_id = String.to_integer(entry["commentInnerId"])
      body = Map.fetch!(expected, inner_id)

      assert entry["comment"]["innerId"] == entry["commentInnerId"]
      assert entry["comment"]["body"]["html"] == body.html
      assert entry["comment"]["body"]["json"] == body.json
      assert entry["comment"]["bodyVersion"] == body.version
    end

    assert Enum.map(entries, & &1["comment"]["bodyVersion"]) |> Enum.sort() == [1, 2]
    assert body_queries == 1
  end

  test "missing body reports the same message on the body and bodyVersion paths" do
    {community, post, _, user} = mock_article(:post)

    {:ok, comment} = create_comment(community, post, user, "deleted body")
    Repo.delete!(Repo.get_by!(CommentBody, comment_id: comment.id))

    variables = %{"comment" => comment_input(community, post, comment)}

    assert {:ok, %{errors: [body_error]}} =
             Absinthe.run(@one_comment_body_only, Schema, variables: variables, context: %{})

    assert body_error.message == "comment body not found"
    assert body_error.path == ["oneComment", "body"]

    assert {:ok, %{errors: [version_error]}} =
             Absinthe.run(@one_comment_version_only, Schema, variables: variables, context: %{})

    assert version_error.message == "comment body not found"
    assert version_error.path == ["oneComment", "bodyVersion"]
  end

  test "commentReconcileStates reports a missing body loaded through the shared loader" do
    {community, post, _, user} = mock_article(:post)

    {:ok, present} = create_comment(community, post, user, "present body")
    {:ok, missing} = create_comment(community, post, user, "missing body")
    Repo.delete!(Repo.get_by!(CommentBody, comment_id: missing.id))

    variables = %{
      "article" => article_input(community, post),
      "commentInnerIds" => Enum.map([present, missing], &Integer.to_string(&1.inner_id))
    }

    assert {:ok, %{errors: [error]}} =
             Absinthe.run(@reconcile, Schema, variables: variables, context: %{})

    assert error.message == "comment body not found"
    assert error.path == ["commentReconcileStates", "entries", 1, "comment", "body"]
  end

  test "commentPage returns every timeline entry with its body without extra SQL" do
    {community, post, _, user} = mock_article(:post)
    comments = for index <- 1..3, do: create_comment!(community, post, user, "page #{index}")
    variables = %{"article" => article_input(community, post), "mode" => "TIMELINE"}

    {with_page, without_page, with_queries, without_queries} = page_pair(variables)

    assert with_page["pinnedEntries"] == []
    assert entry_inner_ids(with_page["entries"]) == expected_inner_ids(comments)
    assert entry_inner_ids(without_page["entries"]) == expected_inner_ids(comments)

    assert_bodies(with_page["entries"], comments)
    assert_same_budget(with_queries, without_queries, 1)
  end

  test "commentPage keeps pinned entries separate and reads each body once" do
    {community, post, _, user} = mock_article(:post)

    [pinned | rest] =
      for index <- 1..3, do: create_comment!(community, post, user, "pin #{index}")

    {:ok, _} = CMS.Comments.pin_comment(pinned, user, Ecto.UUID.generate())

    variables = %{"article" => article_input(community, post), "mode" => "TIMELINE"}
    {with_page, without_page, with_queries, without_queries} = page_pair(variables)

    assert [with_pinned] = with_page["pinnedEntries"]
    assert [without_pinned] = without_page["pinnedEntries"]
    assert_body(with_pinned, pinned)
    assert without_pinned["innerId"] == Integer.to_string(pinned.inner_id)

    refute Integer.to_string(pinned.inner_id) in entry_inner_ids(with_page["entries"])

    assert entry_inner_ids(with_page["entries"]) == expected_inner_ids(rest)
    assert entry_inner_ids(without_page["entries"]) == expected_inner_ids(rest)

    assert_bodies(with_page["entries"], rest)
    assert_same_budget(with_queries, without_queries, 2)
  end

  test "reply previews keep their parent, reply identities and bodies without extra SQL" do
    {community, post, _, user} = mock_article(:post)
    parent = create_comment!(community, post, user, "parent body")

    replies =
      Enum.map(1..2, fn index ->
        {:ok, reply} =
          CMS.Comments.reply_comment(
            parent,
            mock_comment("reply #{index}"),
            user,
            Ecto.UUID.generate()
          )

        reply
      end)

    variables = %{"article" => article_input(community, post), "mode" => "REPLIES"}
    {with_page, without_page, with_queries, without_queries} = page_pair(variables)

    assert [parent_entry] = with_page["entries"]
    assert [without_parent] = without_page["entries"]
    assert_body(parent_entry, parent)
    assert parent_entry["innerId"] == without_parent["innerId"]

    assert reply_inner_ids(parent_entry["replies"]) == expected_inner_ids(replies)
    assert reply_inner_ids(without_parent["replies"]) == expected_inner_ids(replies)

    assert_bodies(parent_entry["replies"], replies)
    assert_same_budget(with_queries, without_queries, 3)
  end

  defp page_pair(variables) do
    {with_body, with_queries} =
      capture_comment_body_queries(fn ->
        Absinthe.run(@page_with_body, Schema, variables: variables, context: %{})
      end)

    {without_body, without_queries} =
      capture_comment_body_queries(fn ->
        Absinthe.run(@page_without_body, Schema, variables: variables, context: %{})
      end)

    assert {:ok, %{data: %{"commentPage" => with_page}}} = with_body
    assert {:ok, %{data: %{"commentPage" => without_page}}} = without_body

    {with_page, without_page, with_queries, without_queries}
  end

  defp assert_bodies(entries, comments) do
    by_inner_id = Map.new(comments, &{Integer.to_string(&1.inner_id), &1})

    Enum.each(entries, fn entry ->
      assert_body(entry, Map.fetch!(by_inner_id, entry["innerId"]))
    end)
  end

  defp assert_body(entry, comment) do
    body = Repo.get_by!(CommentBody, comment_id: comment.id)

    assert entry["innerId"] == Integer.to_string(comment.inner_id)
    assert entry["body"]["html"] == body.html
    assert entry["body"]["json"] == body.json
    assert entry["bodyVersion"] == body.version
  end

  defp assert_same_budget(with_queries, without_queries, expected_queries) do
    assert with_queries == without_queries
    assert with_queries == expected_queries
  end

  defp entry_inner_ids(entries), do: entries |> Enum.map(& &1["innerId"]) |> Enum.sort()
  defp reply_inner_ids(replies), do: entry_inner_ids(replies)

  defp expected_inner_ids(comments) do
    comments |> Enum.map(&Integer.to_string(&1.inner_id)) |> Enum.sort()
  end

  test "editor content skips interactions while deep links keep the complete Comment" do
    {community, post, _, author} = mock_article(:post)
    {:ok, comment} = create_comment(community, post, author, "Editor body")

    query = """
    query EditorBody($comment: CommentPathInput!) {
      commentBody(comment: $comment) { innerId body { json } bodyVersion }
    }
    """

    variables = %{"comment" => comment_input(community, post, comment)}

    {{:ok, result}, sql} =
      capture_all_queries(fn -> Absinthe.run(query, Schema, variables: variables) end)

    refute Map.has_key?(result, :errors)
    content = result.data["commentBody"]
    assert content["innerId"] == to_string(comment.inner_id)
    assert content["body"]["json"] != ""
    assert content["bodyVersion"] == Repo.get_by!(CommentBody, comment_id: comment.id).version

    refute Enum.any?(
             sql,
             &String.contains?(&1, [
               "interaction_reaction_stats",
               "comments_upvotes",
               "interaction_member_previews",
               "post_solutions",
               "interaction_reactions",
               ~s("users")
             ])
           )

    assert Enum.count(sql, &String.contains?(&1, "comment_bodies")) == 1
    body_sql = Enum.find(sql, &String.contains?(&1, "comment_bodies"))
    refute String.contains?(body_sql, [~s(."html"), ~s(."markdown"), ~s(."plain_text")])
    IO.puts("FrontDesk SQL: editor body=#{length(sql)}")

    {{:ok, full}, full_sql} =
      capture_all_queries(fn -> Absinthe.run(@one_comment, Schema, variables: variables) end)

    refute Map.has_key?(full, :errors)
    assert full.data["oneComment"]["bodyVersion"] == content["bodyVersion"]
    assert Enum.any?(full_sql, &String.contains?(&1, "interaction_reaction_stats"))

    Repo.insert!(%CMS.Model.ArticleReviewBlock{
      article_id: post.id,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:ok, denied} = Absinthe.run(query, Schema, variables: variables)
    assert denied.data["commentBody"] == nil
    assert denied.errors != []
  end

  test "editor content returns a lookup error when the comment body is missing" do
    {community, post, _, author} = mock_article(:post)
    {:ok, comment} = create_comment(community, post, author, "Missing editor body")
    Repo.delete!(Repo.get_by!(CommentBody, comment_id: comment.id))

    query = """
    query EditorBody($comment: CommentPathInput!) {
      commentBody(comment: $comment) { innerId body { json } bodyVersion }
    }
    """

    assert {:ok, %{data: %{"commentBody" => nil}, errors: [_ | _]}} =
             Absinthe.run(query, Schema,
               variables: %{"comment" => comment_input(community, post, comment)}
             )
  end

  defp capture_all_queries(fun) do
    owner = self()
    ref = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]

    :ok =
      :telemetry.attach(
        ref,
        event,
        fn _, _, meta, {owner, ref} ->
          if self() == owner or owner in Process.get(:"$callers", []) do
            send(owner, {ref, meta.query})
          end
        end,
        {owner, ref}
      )

    try do
      {fun.(), drain_all_queries(ref, [])}
    after
      :telemetry.detach(ref)
    end
  end

  defp drain_all_queries(ref, acc) do
    receive do
      {^ref, sql} -> drain_all_queries(ref, [sql | acc])
    after
      0 -> acc
    end
  end

  defp create_comment!(community, post, user, text) do
    {:ok, comment} = create_comment(community, post, user, text)
    comment
  end

  defp create_comment(community, post, user, text) do
    CMS.Comments.create_comment(
      community,
      :post,
      article_inner_id(post, community),
      mock_comment(text),
      user,
      Ecto.UUID.generate()
    )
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
