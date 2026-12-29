defmodule GroupherServer.Test.Query.CMS.MemberPreviewCacheTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.PublicCache
  alias PublicCache.{Cloudflare, Tags}
  alias CMS.Interactions.{MemberPreviews, Model.ConsumerProgress}
  alias CMS.Interactions.Consumers.Publications
  alias CMS.Outbox.InteractionDispatcher

  @meta "meta { latestUpvotedUsers { login } upvotePreviewRevision upvotePreviewPending }"

  setup do
    previous = Application.get_env(:groupher_server, Cloudflare)

    Application.put_env(:groupher_server, Cloudflare,
      zone_id: "preview-test",
      api_token: "preview-test",
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    on_exit(fn ->
      if previous do
        Application.put_env(:groupher_server, Cloudflare, previous)
      else
        Application.delete_env(:groupher_server, Cloudflare)
      end
    end)

    cache = :ets.new(:member_previews, [:set, :public])

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      %{"tags" => tags} = Jason.decode!(body)
      Enum.each(tags, &:ets.match_delete(cache, {{&1, :_}, :_}))
      Req.Test.json(conn, %{success: true})
    end)

    {first, doc, _, author} = mock_article(:doc)
    {:ok, second} = mock_community(author)

    peer = GroupherServer.Test.DocsPublicReadFixture.publish_peer(doc, second)

    {:ok, voter} = db_insert(:user)

    paths =
      for {community, number} <- [{first, doc.inner_id}, {second, peer.inner_id}],
          do: %{community: community.slug, innerId: to_string(number), thread: "DOC"}

    {:ok, cache: cache, paths: paths, doc: doc, author: author, voter: voter, first: first}
  end

  test "a delivered Doc preview purges both anonymous detail and list entries for each binding",
       f do
    readers =
      Enum.flat_map(f.paths, fn path ->
        detail = fn ->
          read("doc", "query($path: ArticlePathInput!) { doc(article: $path) { #{@meta} } }", %{
            path: path
          })["meta"]
        end

        list = fn ->
          page =
            read(
              "docPage",
              "query($site: String!) { docPage(filter: {community: $site}) { entries { id #{@meta} } } }",
              %{site: path.community}
            )

          Enum.find(page["entries"], &(&1["id"] == f.doc.id))["meta"]
        end

        [
          {{Tags.article_detail(path.community, :doc, path.innerId), :detail}, detail},
          {{Tags.article_list(path.community, :doc), :list}, list}
        ]
      end)

    exercise(f, f.doc, readers, :article_content_changed)
  end

  test "a delivered reply preview purges both the comment page and reply page for each binding",
       f do
    {:ok, root} =
      CMS.Comments.create_comment(
        f.first,
        :doc,
        f.doc.inner_id,
        mock_comment(),
        f.author,
        Ecto.UUID.generate()
      )

    root = %{root | request_community_slug: f.first.slug}

    {:ok, reply} =
      CMS.Comments.reply_comment(root, mock_comment(), f.author, Ecto.UUID.generate())

    readers =
      Enum.flat_map(f.paths, fn path ->
        tag = Tags.comments(path.community, :doc, path.innerId)

        comments = fn ->
          page =
            read(
              "commentPage",
              "query($path: ArticlePathInput!) { commentPage(article: $path) { entries { replies { #{@meta} } } } }",
              %{path: path}
            )

          get_in(page, ["entries", Access.at!(0), "replies", Access.at!(0), "meta"])
        end

        replies = fn ->
          page =
            read(
              "commentReplyPage",
              "query($comment: CommentPathInput!) { commentReplyPage(comment: $comment) { entries { #{@meta} } } }",
              %{comment: %{article: path, innerId: to_string(root.inner_id)}}
            )

          get_in(page, ["entries", Access.at!(0), "meta"])
        end

        [{{tag, :comments}, comments}, {{tag, :replies}, replies}]
      end)

    exercise(
      f,
      %{reply | request_community_slug: f.first.slug},
      readers,
      :comments_content_changed
    )
  end

  defp exercise(f, target, readers, event) do
    before = for reader <- readers, do: cached(f.cache, reader)

    assert Enum.all?(
             before,
             &match?(%{"latestUpvotedUsers" => [], "upvotePreviewPending" => false}, &1)
           )

    command = Ecto.UUID.generate()
    assert {:ok, _} = CMS.Interactions.upvote(target, f.voter, command)

    target_type = if event == :article_content_changed, do: "article", else: "comment"
    target_ref = to_string(target.id)

    for {_key, origin} <- readers, do: assert(origin.()["upvotePreviewPending"])
    assert Enum.map(readers, &cached(f.cache, &1)) == before

    assert {:ok, _} = InteractionDispatcher.dispatch()

    progress =
      Repo.get_by!(ConsumerProgress,
        consumer: "cache",
        scope_ref: "preview",
        target_type: target_type,
        target_ref: target_ref,
        type: "upvote",
        emotion: "fixed"
      )

    assert %{requested: 1, applied: 0} = progress
    assert {:ok, _} = Publications.run_cache_target(target_type, target_ref)
    assert %{requested: 1, applied: 1} = Repo.reload!(progress)
    assert :ets.info(f.cache, :size) == 0

    pending = Enum.map(readers, &cached(f.cache, &1))
    assert Enum.all?(pending, & &1["upvotePreviewPending"])

    assert {:ok, _} = MemberPreviews.AsyncPreview.run_target(target_type, target_ref)
    assert %{requested: 2, applied: 1} = Repo.reload!(progress)
    assert {:ok, _} = CMS.Interactions.upvote(target, f.voter, command)
    assert {:ok, _} = InteractionDispatcher.dispatch()
    assert %{requested: 2, applied: 1} = Repo.reload!(progress)
    assert Enum.map(readers, &cached(f.cache, &1)) == pending

    assert {:ok, _} = Publications.run_cache_target(target_type, target_ref)
    assert %{requested: 2, applied: 2} = Repo.reload!(progress)
    assert :ets.info(f.cache, :size) == 0

    for reader <- readers do
      assert %{
               "latestUpvotedUsers" => [%{"login" => login}],
               "upvotePreviewPending" => false,
               "upvotePreviewRevision" => 1
             } = cached(f.cache, reader)

      assert login == f.voter.login
    end
  end

  defp cached(cache, {key, origin}) do
    case :ets.lookup(cache, key) do
      [{^key, value}] ->
        value

      [] ->
        value = origin.()
        :ets.insert(cache, {key, value})
        value
    end
  end

  defp read(key, document, variables) do
    response =
      simu_conn(:guest)
      |> post("/graphql", query: document, variables: variables)
      |> json_response(200)

    refute Map.has_key?(response, "errors"), inspect(response)
    Map.fetch!(response["data"], key)
  end
end
