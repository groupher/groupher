Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostDetailTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase

  @artiment_status """
  query ArtimentStatus($community: String!, $locator: ArtimentStatusInput!) {
    artimentStatus(community: $community, locator: $locator) {
      type status title url
    }
  }
  """

  @moduletag :performance
  @tag scenario_case: "post.detail/read"
  test "loads the same public Post detail for a guest and a signed-in reader" do
    {community, article, _, _} = mock_article(:post)
    {:ok, reader} = db_insert(:user)
    inner_id = to_string(article_inner_id(article, community))
    path = %{community: community.slug, thread: "POST", innerId: inner_id}

    {guest_data, guest_sample} = SqlCase.request(simu_conn(:guest), "Post", %{article: path})

    {reader_data, reader_sample} =
      SqlCase.request(simu_conn(:user, reader), "Post", %{article: path})

    assert %{"post" => %{"innerId" => ^inner_id, "title" => title, "body" => %{"html" => body}}} =
             guest_data

    assert title == article.title
    assert is_binary(body) and body != ""

    assert %{"post" => %{"innerId" => ^inner_id, "title" => ^title, "body" => %{"html" => ^body}}} =
             reader_data

    SqlCase.publish("post.detail/read", guest_sample, %{identity: "guest", size: 1})
    SqlCase.publish("post.detail/read", reader_sample, %{identity: "signed-in-reader", size: 1})
  end

  @tag scenario_case: "post.detail/deleted-status"
  test "returns only status metadata for a trashed Post and distinguishes a missing path" do
    {community, article, _, owner} = mock_article(:post)
    guest = simu_conn(:guest)

    path = %{
      community: community.slug,
      thread: "POST",
      innerId: to_string(article_inner_id(article, community))
    }

    trash_document =
      String.replace(S.Article.m(:trash_article), "mutation(", "mutation TrashArticle(")

    {data, _} =
      SqlCase.request(
        simu_conn(:user, owner),
        "TrashArticle",
        %{article: path, commandId: Ecto.UUID.generate()},
        document: trash_document
      )

    assert %{"trashArticle" => %{"id" => id}} = data
    assert is_binary(id)
    assert_missing_post(guest, path)

    variables = %{
      community: community.slug,
      locator: %{type: "POST", articleInnerId: path.innerId}
    }

    {data, sample} =
      SqlCase.request(guest, "ArtimentStatus", variables, document: @artiment_status)

    assert %{"status" => "DELETED", "title" => title, "url" => url} = data["artimentStatus"]
    assert title == article.title
    assert url == "/#{community.slug}/post/#{path.innerId}"

    SqlCase.publish("post.detail/deleted-status", sample, %{
      identity: "guest",
      visibility: "deleted"
    })

    missing_id = "2147483647"
    assert_missing_post(guest, %{path | innerId: missing_id})
    missing = put_in(variables, [:locator, :articleInnerId], missing_id)
    {data, sample} = SqlCase.request(guest, "ArtimentStatus", missing, document: @artiment_status)
    assert get_in(data || %{}, ["artimentStatus"]) == nil
    assert sample.status == "execution-failed"
  end

  defp assert_missing_post(conn, path) do
    {data, sample} = SqlCase.request(conn, "Post", %{article: path})
    assert get_in(data || %{}, ["post"]) == nil
    assert sample.errorCodes == [6008]
    assert sample.status == "execution-failed"
  end
end
