defmodule GroupherServer.Test.Query.CMS.Interactions.MemberPreviewTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.CMS
  alias CMS.Interactions.MemberPreviews

  @query """
  query ReactionMemberPreview($path: ArticlePathInput!, $comment: ID, $type: ReactionMemberPreviewType!, $emotion: EmotionType) {
    reactionMemberPreview(article: $path, commentInnerId: $comment, type: $type, emotion: $emotion) {
      latestUsers { login }
      previewRevision
      previewPending
    }
  }
  """

  test "confirmed commands expose pending immediately and a fresh request converges even with no new commands" do
    {community, article, _, actor} = mock_article(:post)
    inner_id = article_inner_id(article, community)
    path = %{community: community.slug, thread: "POST", innerId: to_string(inner_id)}

    assert {:ok, comment} =
             CMS.Comments.create_comment(
               community,
               :post,
               inner_id,
               mock_comment(),
               actor,
               Ecto.UUID.generate()
             )

    command = Ecto.UUID.generate()
    assert {:ok, %{preview_requested: true}} = CMS.upvote(article, actor, command)
    assert {:ok, %{preview_requested: true}} = CMS.upvote(article, actor, command)
    assert {:ok, %{preview_requested: false}} = CMS.upvote(article, actor, Ecto.UUID.generate())

    assert {:ok, %{preview_requested: true}} =
             CMS.add_reaction(comment, :heart, actor, Ecto.UUID.generate())

    assert {:ok, %{preview_requested: false}} =
             CMS.add_reaction(comment, :heart, actor, Ecto.UUID.generate())

    article_key = %{path: path, type: "UPVOTE"}

    comment_key = %{
      path: path,
      comment: to_string(comment.inner_id),
      type: "EMOTION",
      emotion: "HEART"
    }

    empty = %{"previewRevision" => 0, "previewPending" => false, "latestUsers" => []}
    assert read(article_key) == %{empty | "previewPending" => true}
    assert read(comment_key) == %{empty | "previewPending" => true}
    assert read(%{comment_key | emotion: "BEER"}) == empty
    assert read(%{article_key | type: "COLLECT"}) == empty

    GroupherServer.Test.PostUpvoteFixture.project!(article)

    assert {:ok, _} = MemberPreviews.run()

    ready = %{
      "previewRevision" => 1,
      "previewPending" => false,
      "latestUsers" => [%{"login" => actor.login}]
    }

    assert read(article_key) == ready
    assert read(comment_key) == ready

    assert {:ok, _} =
             CMS.Dashboard.update(community, :enable, %{post: false}, actor, Ecto.UUID.generate())

    for key <- [article_key, comment_key] do
      assert %{"errors" => [_ | _]} = request(key)
    end
  end

  test "a single member preview queries only the requested dimension" do
    {community, article, _, _actor} = mock_article(:post)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(article, community))
    }

    counter = :counters.new(1, [])
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        Repo.config()[:telemetry_prefix] ++ [:query],
        &__MODULE__.count_list_preview/4,
        counter
      )

    try do
      assert %{"previewRevision" => 0, "latestUsers" => []} = read(%{path: path, type: "UPVOTE"})
      assert :counters.get(counter, 1) == 1
    after
      :telemetry.detach(handler)
    end
  end

  test "a published preview retains its independent revision during Stats repair" do
    {community, article, _, actor} = mock_article(:post)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(article, community))
    }

    assert {:ok, _} = CMS.upvote(article, actor, Ecto.UUID.generate())
    GroupherServer.Test.PostUpvoteFixture.project!(article)
    assert {:ok, _} = MemberPreviews.run()
    key = %{path: path, type: "UPVOTE"}
    assert %{"previewRevision" => 1, "latestUsers" => [%{"login" => login}]} = read(key)
    assert login == actor.login

    counter = :counters.new(1, [])
    pid = self()
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        Repo.config()[:telemetry_prefix] ++ [:query],
        fn _, _, _, _ -> if self() == pid, do: :counters.add(counter, 1, 1) end,
        nil
      )

    try do
      assert %{latest_users: [%{login: ^login}], preview_revision: 1} =
               CMS.Interactions.Projection.AsyncRead.member_preview(
                 "article",
                 "upvote",
                 "fixed",
                 article.id
               )

      assert :counters.get(counter, 1) == 1
    after
      :telemetry.detach(handler)
    end

    assert {1, _} =
             Repo.delete_all(
               from(s in CMS.Interactions.Model.ReactionStats,
                 where: s.article_id == ^article.id and s.type == "upvote"
               )
             )

    assert {:ok, :scheduled} = CMS.Interactions.Projection.AsyncStats.repair(article.id)
    assert %{"previewRevision" => 1, "latestUsers" => [%{"login" => ^login}]} = read(key)
  end

  test "a Lite page reads upvote previews once for all selected rows and skips them when omitted" do
    {community, first, _, actor} = mock_article(:post)
    {_, second, _, _} = mock_article(:post, community, actor)
    ids = MapSet.new([first.id, second.id])

    counter = :counters.new(1, [])
    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        Repo.config()[:telemetry_prefix] ++ [:query],
        &__MODULE__.count_list_preview/4,
        counter
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    read_page = fn selection ->
      document =
        "query($site: String!) { postPage(filter: {community: $site}) { entries { id #{selection} } } }"

      response =
        simu_conn(:guest)
        |> post("/graphql", query: document, variables: %{site: community.slug})
        |> json_response(200)

      refute Map.has_key?(response, "errors"), inspect(response)
      entries = response["data"]["postPage"]["entries"]
      assert MapSet.new(entries, & &1["id"]) == ids
      entries
    end

    read_page.("")
    assert :counters.get(counter, 1) == 0
    entries = read_page.("meta { latestUpvotedUsers { login } upvotePreviewPending }")

    assert Enum.all?(
             entries,
             &(&1["meta"] == %{"latestUpvotedUsers" => [], "upvotePreviewPending" => false})
           )

    assert :counters.get(counter, 1) == 1
  end

  @doc false
  def count_list_preview(_event, _measurements, %{query: query}, counter) do
    if String.contains?(query, "interaction_member_previews") and
         String.contains?(query, "interaction_consumer_progress") do
      :counters.add(counter, 1, 1)
    end
  end

  defp read(key), do: request(key) |> Map.fetch!("data") |> Map.fetch!("reactionMemberPreview")

  defp request(variables) do
    conn = post(simu_conn(:guest), "/graphql", %{query: @query, variables: variables})
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    json_response(conn, 200)
  end
end
