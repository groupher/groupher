Code.require_file("../support/comment_plan.exs", __DIR__)
Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.CommentPageTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase
  @moduletag :performance

  @tag scenario_case: "comment.page/author-scaling"
  test "uses the actual public PagedComments operation at 10 and 50 roots" do
    fixture = comments(50)

    for size <- [10, 50] do
      {page, sample} = page(fixture, offset_page(1, size), author_probe())
      assert_ids(page["entries"], Enum.take(fixture.ids, size))
      assert page["pinnedEntries"] == []
      assert Enum.all?(page["entries"], &is_binary(get_in(&1, ["author", "login"])))
      SqlCase.publish("comment.page/author-scaling", sample, dimensions(size))
    end
  end

  @tag scenario_case: "comment.page/offset-next-page"
  test "traverses successive offset pages and verifies boundaries" do
    fixture = comments(20)
    {first, sample1} = page(fixture, offset_page(1, 10))
    {next, sample2} = page(fixture, offset_page(2, 10))
    assert [true, false] == Enum.map([first, next], &get_in(&1, ["pageInfo", "hasNextPage"]))
    assert [false, true] == Enum.map([first, next], &get_in(&1, ["pageInfo", "hasPreviousPage"]))
    assert_ids(first["entries"] ++ next["entries"], fixture.ids)
    assert first["pinnedEntries"] ++ next["pinnedEntries"] == []
    SqlCase.publish("comment.page/offset-next-page", sample1, dimensions(10, %{page: 1}))
    SqlCase.publish("comment.page/offset-next-page", sample2, dimensions(10, %{page: 2}))
  end

  @tag scenario_case: "comment.page/cursor-next-page"
  test "traverses successive cursor pages at the configured revision" do
    fixture = comments(20)

    assert {:ok, %{pagi_revision: revision}} =
             CMS.Dashboard.update(
               fixture.community,
               :pagi_mode,
               %{mode: :load_more, mobile_mode: :infinite_scroll, expected_revision: 0},
               fixture.owner,
               Ecto.UUID.generate()
             )

    assert revision == 1
    {first, sample1} = page(fixture, %{cursor: %{first: 10, configRevision: revision}})
    cursor = get_in(first, ["pageInfo", "endCursor"])
    assert is_binary(cursor)
    next_request = %{cursor: %{first: 10, configRevision: revision, after: cursor}}
    {next, sample2} = page(fixture, next_request)
    assert [true, false] == Enum.map([first, next], &get_in(&1, ["pageInfo", "hasNextPage"]))
    assert_ids(first["entries"] ++ next["entries"], fixture.ids)
    assert first["pinnedEntries"] ++ next["pinnedEntries"] == []

    SqlCase.publish(
      "comment.page/cursor-next-page",
      sample1,
      dimensions(10, %{api: "cursor", page: 1, configRevision: revision})
    )

    SqlCase.publish(
      "comment.page/cursor-next-page",
      sample2,
      dimensions(10, %{api: "cursor", page: 2, configRevision: revision})
    )
  end

  @tag scenario_case: "comment.page/nested"
  test "returns the pinned entry and a reply pointing to its parent" do
    fixture = comments(3)
    [root | _] = fixture.roots

    assert {:ok, reply} =
             CMS.Comments.reply_comment(root, mock_comment(), fixture.owner, Ecto.UUID.generate())

    assert {:ok, _} = CMS.Comments.pin_comment(root, fixture.owner, Ecto.UUID.generate())
    {page, sample} = page(fixture, offset_page(1, 10))
    assert [pinned] = page["pinnedEntries"]
    assert pinned["innerId"] == to_string(root.inner_id)
    assert [child] = pinned["replies"]
    assert child["innerId"] == to_string(reply.inner_id)
    assert get_in(child, ["replyToComment", "innerId"]) == to_string(root.inner_id)
    assert_ids(page["entries"], Enum.reject(fixture.ids, &(&1 == to_string(root.inner_id))))

    SqlCase.publish(
      "comment.page/nested",
      sample,
      dimensions(length(page["entries"]), %{requestedSize: 10, replies: 1, pinned: 1})
    )
  end

  @tag :nightly_performance
  @tag scenario_case: "comment.page/deep-pagination"
  test "measures matching deep offset and cursor pages on 220 roots" do
    fixture = comments(220)
    expected = Enum.slice(fixture.ids, 180, 20)

    {offset, offset_sample} = page(fixture, offset_page(10, 20))
    assert_ids(offset["entries"], expected)
    assert offset["pageInfo"]["hasNextPage"]

    {offset_page, offset_plan} =
      GroupherServer.Performance.CommentPlan.capture(:offset, fn ->
        read_page(fixture, offset_page(10, 20))
      end)

    assert_ids(offset_page["entries"], expected)

    assert {:ok, %{pagi_revision: 1}} =
             CMS.Dashboard.update(
               fixture.community,
               :pagi_mode,
               %{mode: :load_more, mobile_mode: :infinite_scroll, expected_revision: 0},
               fixture.owner,
               Ecto.UUID.generate()
             )

    prefix_end =
      Enum.reduce(1..9, nil, fn _page, after_cursor ->
        anchor =
          gq_query(simu_conn(:guest), SqlCase.document("PagedComments"), %{
            article: fixture.article,
            mode: "REPLIES",
            filter: %{sort: "ASC_INSERTED"},
            pagi: %{cursor: %{first: 20, configRevision: 1, after: after_cursor}}
          })

        assert is_binary(anchor["pageInfo"]["endCursor"])
        anchor["pageInfo"]["endCursor"]
      end)

    {cursor, cursor_sample} =
      page(fixture, %{cursor: %{first: 20, configRevision: 1, after: prefix_end}})

    assert_ids(cursor["entries"], expected)
    assert cursor["pageInfo"]["hasNextPage"]

    {cursor_page, cursor_plan} =
      GroupherServer.Performance.CommentPlan.capture(:cursor, fn ->
        read_page(fixture, %{cursor: %{first: 20, configRevision: 1, after: prefix_end}})
      end)

    assert_ids(cursor_page["entries"], expected)

    SqlCase.publish(
      "comment.page/deep-pagination",
      Map.put(offset_sample, :queryPlan, offset_plan),
      dimensions(20, %{depth: 180, population: 220})
    )

    SqlCase.publish(
      "comment.page/deep-pagination",
      Map.put(cursor_sample, :queryPlan, cursor_plan),
      dimensions(20, %{api: "cursor", configRevision: 1, depth: 180, population: 220})
    )
  end

  defp comments(size) do
    {community, article, _, owner} = mock_article(:post)
    inner_id = article_inner_id(article, community)

    authors =
      for _ <- 1..5 do
        {:ok, author} = db_insert(:user, mock_attrs(:user))
        author
      end

    roots =
      authors
      |> Stream.cycle()
      |> Enum.take(size)
      |> Enum.map(fn author ->
        {:ok, comment} =
          CMS.Comments.create_comment(
            community,
            :post,
            inner_id,
            mock_comment(),
            author,
            Ecto.UUID.generate()
          )

        comment
      end)

    %{
      community: community,
      owner: owner,
      article: %{community: community.slug, thread: "POST", innerId: to_string(inner_id)},
      roots: roots,
      ids: Enum.map(roots, &to_string(&1.inner_id))
    }
  end

  defp author_probe do
    if System.get_env("SCENARIO_INJECT_COMMENT_N_PLUS_ONE") == "1" do
      [
        probe: fn body ->
          entries = get_in(body, ["data", "commentPage", "entries"]) || []

          Enum.each(entries, fn entry ->
            login = get_in(entry, ["author", "login"])
            Repo.get_by!(User, login: login)
          end)
        end
      ]
    else
      []
    end
  end

  defp page(fixture, pagi, opts \\ []) do
    {data, sample} =
      SqlCase.request(
        simu_conn(:guest),
        "PagedComments",
        %{
          article: fixture.article,
          mode: "REPLIES",
          filter: %{sort: "ASC_INSERTED"},
          pagi: pagi
        },
        opts
      )

    assert sample.status == "collected",
           inspect(Map.take(sample, [:operation, :status, :unattributed]))

    assert %{"commentPage" => page} = data
    {page, sample}
  end

  defp read_page(fixture, pagi) do
    gq_query(simu_conn(:guest), SqlCase.document("PagedComments"), %{
      article: fixture.article,
      mode: "REPLIES",
      filter: %{sort: "ASC_INSERTED"},
      pagi: pagi
    })
  end

  defp offset_page(page, size), do: %{offset: %{page: page, size: size, configRevision: 0}}

  defp assert_ids(entries, ids), do: assert(Enum.map(entries, & &1["innerId"]) == ids)

  defp dimensions(size, extra \\ %{}) do
    Map.merge(
      %{size: size, identity: "guest", api: "offset", configRevision: 0, authors: 5},
      extra
    )
  end
end
