Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.GraphqlNPlusOneTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Performance
  alias Performance.SqlCase

  @moduletag :performance

  @tag scenario_case: "post.page/selection-scaling"
  test "PagedPosts selection scales from one to twenty" do
    article_page(:post, "PagedPosts", "postPage", "post.page/selection-scaling")
  end

  @tag scenario_case: "doc.page/selection-scaling"
  test "PagedDocs selection scales from one to twenty" do
    article_page(:doc, "PagedDocs", "docPage", "doc.page/selection-scaling")
  end

  @tag scenario_case: "comment.page/selection-scaling"
  test "PagedComments selection scales from one to twenty" do
    fixture_started = System.monotonic_time()
    {community, post, owner, comments} = comment_fixture()

    for comment <- comments do
      assert {:ok, _} =
               CMS.Comments.reply_comment(comment, mock_comment(), owner, Ecto.UUID.generate())

      assert {:ok, _} = CMS.Interactions.emotion(comment, :downvote, owner, Ecto.UUID.generate())
    end

    GroupherServer.Test.MemberPreviewFixture.refresh_emotions!(comments)
    article = article_path(community, post)
    ids = Enum.map(comments, &to_string(&1.inner_id))

    measure(
      "comment.page/selection-scaling",
      "PagedComments",
      "guest",
      fixture_started,
      ["pagi", "offset", "size"],
      fn size ->
        %{article: article, mode: "REPLIES", filter: %{sort: "ASC_INSERTED"}, pagi: offset(size)}
      end,
      fn -> simu_conn(:guest) end,
      fn data, size ->
        page = data["commentPage"]
        assert page["pinnedEntries"] == []
        assert Enum.map(page["entries"], & &1["innerId"]) == Enum.take(ids, size)
        assert Enum.all?(page["entries"], &is_binary(get_in(&1, ["author", "login"])))
        assert Enum.all?(page["entries"], &(length(&1["replies"]) == 1))

        for entry <- page["entries"] do
          assert is_binary(get_in(entry, ["body", "html"]))
          assert [%{"replyToComment" => %{"innerId" => parent}}] = entry["replies"]
          assert parent == entry["innerId"]
          assert Enum.any?(entry["emotions"], &(&1["type"] == "DOWNVOTE" and &1["count"] > 0))
        end
      end,
      probe: fn body ->
        if System.get_env("SCENARIO_INJECT_COMMENT_N_PLUS_ONE") == "1" do
          for entry <- get_in(body, ["data", "commentPage", "entries"]) do
            Repo.get_by!(User, login: get_in(entry, ["author", "login"]))
          end
        end
      end
    )
  end

  @tag scenario_case: "article.interaction-states/batch-scaling"
  test "ArticleInteractionStates reads private states at one and twenty paths" do
    fixture_started = System.monotonic_time()
    {community, viewer, articles} = articles(:post)
    paths = Enum.map(articles, &article_path(community, &1))

    {:ok, folder} = Accounts.CollectFolders.create(%{title: "Scenario folder"}, viewer)

    for article <- Enum.take_every(articles, 2) do
      assert {:ok, _} = CMS.Interactions.upvote(article, viewer, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(article, :beer, viewer, Ecto.UUID.generate())
      assert {:ok, _} = Accounts.CollectFolders.add(article, folder.id, viewer)
    end

    measure(
      "article.interaction-states/batch-scaling",
      "ArticleInteractionStates",
      "signed-in",
      fixture_started,
      ["paths"],
      fn size -> %{paths: Enum.take(paths, size)} end,
      fn -> simu_conn(:user, viewer) end,
      fn data, size ->
        results = data["articleInteractionStates"]

        assert Enum.map(results, &Map.take(&1, ["community", "thread", "innerId"])) ==
                 Enum.map(
                   Enum.take(paths, size),
                   &%{"community" => &1.community, "thread" => &1.thread, "innerId" => &1.innerId}
                 )

        assert Enum.map(results, & &1["viewerHasUpvoted"]) ==
                 Enum.map(0..(size - 1), &(rem(&1, 2) == 0))

        assert Enum.map(results, & &1["viewerHasCollected"]) ==
                 Enum.map(0..(size - 1), &(rem(&1, 2) == 0))

        assert Enum.map(results, & &1["viewerEmotion"]) ==
                 Enum.map(0..(size - 1), &if(rem(&1, 2) == 0, do: "BEER", else: nil))
      end
    )
  end

  @tag scenario_case: "comment.viewer-states/batch-scaling"
  test "CommentViewerStates reads private states at one and twenty ids" do
    fixture_started = System.monotonic_time()
    {community, post, viewer, comments} = comment_fixture()
    ids = Enum.map(comments, &to_string(&1.inner_id))

    for comment <- Enum.take_every(comments, 2) do
      assert {:ok, _} = CMS.Interactions.upvote(comment, viewer, Ecto.UUID.generate())
      assert {:ok, _} = CMS.Interactions.emotion(comment, :downvote, viewer, Ecto.UUID.generate())
    end

    measure(
      "comment.viewer-states/batch-scaling",
      "CommentViewerStates",
      "signed-in",
      fixture_started,
      ["commentInnerIds"],
      fn size ->
        %{article: article_path(community, post), commentInnerIds: Enum.take(ids, size)}
      end,
      fn -> simu_conn(:user, viewer) end,
      fn data, size ->
        results = data["commentViewerStates"]
        assert Enum.map(results, & &1["innerId"]) == Enum.take(ids, size)

        assert Enum.map(results, & &1["viewerHasUpvoted"]) ==
                 Enum.map(0..(size - 1), &(rem(&1, 2) == 0))

        assert Enum.map(results, fn row ->
                 Enum.any?(
                   row["emotions"],
                   &(&1["type"] == "DOWNVOTE" and &1["viewerHasReacted"])
                 )
               end) == Enum.map(0..(size - 1), &(rem(&1, 2) == 0))
      end
    )
  end

  defp article_page(thread, operation, field, key) do
    fixture_started = System.monotonic_time()
    {community, owner, articles} = articles(thread)

    {:ok, tag} =
      CMS.Communities.create_tag(
        community,
        thread,
        mock_attrs(:community_tag),
        owner,
        Ecto.UUID.generate()
      )

    for article <- articles do
      assert {:ok, _} = CMS.Communities.set_tag(article, tag.id, owner, Ecto.UUID.generate())
      {:ok, voter} = db_insert(:user)
      assert {:ok, _} = CMS.Interactions.upvote(article, voter, Ecto.UUID.generate())
    end

    GroupherServer.Test.PostUpvoteFixture.project!(community)
    GroupherServer.Test.MemberPreviewFixture.refresh!()
    expected = Map.new(articles, &{to_string(article_inner_id(&1, community)), &1.title})

    measure(
      key,
      operation,
      "guest",
      fixture_started,
      ["pagi", "offset", "size"],
      fn size -> %{filter: %{community: community.slug}, pagi: offset(size)} end,
      fn -> simu_conn(:guest) end,
      fn data, size ->
        page = data[field]
        entries = page["entries"]
        assert page["pinnedEntries"] == []
        assert length(entries) == size
        assert length(Enum.uniq_by(entries, & &1["innerId"])) == size

        for entry <- entries do
          assert expected[entry["innerId"]] == entry["title"]
          assert get_in(entry, ["community", "slug"]) == community.slug
          assert is_binary(get_in(entry, ["author", "login"]))
          assert Enum.any?(entry["communityTags"], &(&1["id"] == to_string(tag.id)))
          assert [%{"login" => login} | _] = get_in(entry, ["meta", "latestUpvotedUsers"])
          assert is_binary(login)
        end

        if size == 20 do
          assert length(Enum.uniq_by(entries, &get_in(&1, ["author", "login"]))) > 1
        end
      end
    )
  end

  defp articles(thread) do
    {community, first, _, owner} = mock_article(thread)

    rest =
      for _ <- 1..19 do
        {:ok, author} = db_insert(:user)
        {_, article, _, _} = mock_article(thread, community, author)
        article
      end

    {community, owner, [first | rest]}
  end

  defp comment_fixture do
    {community, post, _, owner} = mock_article(:post)

    comments =
      for _ <- 1..20 do
        {:ok, author} = db_insert(:user)

        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :post,
            article_inner_id(post, community),
            mock_comment(),
            author,
            Ecto.UUID.generate()
          )

        comment
      end

    {community, post, owner, comments}
  end

  defp article_path(community, post) do
    %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }
  end

  defp offset(size), do: %{offset: %{page: 1, size: size, configRevision: 0}}

  defp measure(
         key,
         operation,
         identity,
         fixture_started,
         scale_path,
         variables,
         conn,
         verify,
         opts \\ []
       ) do
    fixture_us =
      System.convert_time_unit(System.monotonic_time() - fixture_started, :native, :microsecond)

    secret = :crypto.strong_rand_bytes(32)
    # Record the declared scale separately from the proof of the remaining inputs.
    dimension_path = Enum.join(scale_path, ".")
    # Compare actual non-scale input within this isolated fixture without publishing its values.
    ids =
      for size <- [1, 20] do
        vars = variables.(size)
        {warm_data, warm_sample} = SqlCase.request(conn.(), operation, vars)
        assert warm_sample.status == "collected"
        verify.(warm_data, size)
        {data, sample} = SqlCase.request(conn.(), operation, vars, opts)
        assert sample.status == "collected"
        verify.(data, size)

        records =
          case Map.values(data) do
            [%{"entries" => entries}] -> entries
            [entries] when is_list(entries) -> entries
          end

        record_ids = Enum.map(records, & &1["innerId"])
        assert length(record_ids) == size
        assert length(Enum.uniq(record_ids)) == size
        json_vars = vars |> Jason.encode!() |> Jason.decode!()
        actual_scale = get_in(json_vars, scale_path)
        assert if(is_list(actual_scale), do: length(actual_scale), else: actual_scale) == size
        normalized = put_in(json_vars, scale_path, :scale)

        proof =
          :crypto.mac(:hmac, :sha256, secret, :erlang.term_to_binary(normalized))
          |> Base.encode16(case: :lower)

        sample =
          Map.merge(sample, %{
            scaling: %{path: scale_path, inputProof: proof, records: length(record_ids)},
            fixtureUs: fixture_us,
            warmupUs: warm_sample.elapsedUs
          })

        SqlCase.publish(key, sample, %{
          identity: identity,
          fixture: "n-plus-one-v1",
          scalePath: dimension_path,
          size: size
        })

        record_ids
      end

    [small, large] = ids
    assert small == Enum.take(large, 1)
  end
end
