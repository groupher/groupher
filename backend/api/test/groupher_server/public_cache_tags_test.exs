defmodule GroupherServer.PublicCacheTagsTest do
  use ExUnit.Case, async: true

  alias GroupherServer.PublicCache
  alias PublicCache.Tags

  @tag_fixture_path Path.expand(
                      "../../../../packages/contracts/fixtures/public-cache-tags-v1.json",
                      __DIR__
                    )

  test "matches the shared cross-language tag vectors" do
    %{"vectors" => vectors} = @tag_fixture_path |> File.read!() |> Jason.decode!()

    Enum.each(vectors, fn %{"type" => type, "input" => input, "expected" => expected} ->
      actual =
        case type do
          "community" ->
            Tags.community(input["community"])

          "articleList" ->
            Tags.article_list(input["community"], input["thread"])

          "articleDetail" ->
            Tags.article_detail(input["community"], input["thread"], input["innerId"])

          "comments" ->
            Tags.comments(input["community"], input["thread"], input["innerId"])

          "commentsList" ->
            Tags.comments_list(input["community"])

          "ticketList" ->
            Tags.ticket_list(input["community"])

          "ticketDetail" ->
            Tags.ticket_detail(input["community"], input["innerId"])

          "tags" ->
            Tags.tags(input["community"], input["thread"])

          "docTree" ->
            Tags.doc_tree(input["community"])
        end

      assert actual == expected
    end)
  end

  test "generates canonical tags for each public scope" do
    assert Tags.community("home") == "community[home]"
    assert Tags.article_list("home", :post) == "community[home]-thread[POST]-articles"

    assert Tags.article_detail("home", :post, 42) ==
             "community[home]-thread[POST]-article[42]"

    assert Tags.comments("home", :post, 42) ==
             "community[home]-thread[POST]-article[42]-comments"

    assert Tags.comments_list("home") == "community[home]-comments"
    assert Tags.ticket_list("home") == "community[home]-tickets"
    assert Tags.ticket_detail("home", 42) == "community[home]-ticket[42]"

    assert Tags.tags("home", :post) == "community[home]-thread[POST]-tags"
    assert Tags.doc_tree("home") == "community[home]-doc-tree"
  end
end
