defmodule GroupherServer.Performance.SqlTraceTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlTrace

  test "tags a real GraphQL response with one SQL window and excludes ordinary requests" do
    {community, post, _, _} = mock_article(:post)

    article = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(post, community))
    }

    params = %{
      "query" =>
        "query ScenarioPost($article: ArticlePathInput!) { post(article: $article) { title } }",
      "variables" => %{"article" => article}
    }

    conn = Plug.Test.conn(:post, "/graphql", params)
    plain = SqlTrace.call(conn, SqlTrace.init([]))
    assert get_resp_header(plain, "x-groupher-scenario-sql") == []
    assert %{"data" => %{"post" => %{"title" => _}}} = Jason.decode!(plain.resp_body)

    traced =
      conn
      |> put_req_header("x-groupher-scenario-sql", "1")
      |> SqlTrace.call(SqlTrace.init([]))

    assert [header] = get_resp_header(traced, "x-groupher-scenario-sql")

    assert %{"requestId" => request_id, "status" => "collected", "sqlCount" => count} =
             Jason.decode!(header)

    assert {:ok, _} = Ecto.UUID.cast(request_id)
    assert count > 0
    refute header =~ community.slug
  end
end
