Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.PostViewTrackingTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{Analysis, Performance}
  alias Analysis.Model.MetricEvent
  alias Performance.SqlCase

  @moduletag :performance

  @tag scenario_case: "post.track-view/first"
  test "isolates the view write from article reads and checks committed public stats" do
    fixture = fixture()
    assert_view(fixture, "post.track-view/first")
  end

  @tag scenario_case: "post.track-view/immediate-retry"
  test "an immediate retry keeps one view and one analytics event" do
    fixture = fixture()
    {first, _} = request_view(fixture.conn, fixture)
    assert first["tracked"]
    retry = assert_view(fixture, "post.track-view/immediate-retry")
    assert retry["articleStats"]["viewsRevision"] == first["articleStats"]["viewsRevision"]
  end

  @tag scenario_case: "post.track-view/excluded-bot"
  test "a self-reported bot resolves the Post without adding a view or analytics event" do
    fixture = fixture()
    bot = simu_conn(:guest) |> put_req_header("user-agent", "ExampleBot/1.0")
    {response, sample} = request_view(bot, fixture)
    assert response["tracked"] == false
    assert response["articleStats"]["views"] == 0
    assert_committed(fixture, 0)

    SqlCase.publish("post.track-view/excluded-bot", sample, %{
      identity: "self-reported-bot",
      size: 1
    })
  end

  defp fixture do
    {community, post, _, _} = mock_article(:post)
    {:ok, reader} = db_insert(:user)

    %{
      conn: simu_conn(:user, reader),
      id: post.id,
      article: %{
        community: community.slug,
        thread: "POST",
        innerId: to_string(article_inner_id(post, community))
      }
    }
  end

  defp assert_view(fixture, key) do
    {response, sample} = request_view(fixture.conn, fixture)
    assert response["tracked"] == true
    assert get_in(response, ["viewerState", "viewerHasViewed"]) == true
    assert response["articleStats"]["views"] == 1
    assert_committed(fixture, 1)
    SqlCase.publish(key, sample, %{identity: "signed-in-reader", size: 1})
    response
  end

  defp assert_committed(fixture, expected) do
    article = fixture.article
    assert {:ok, %{id: id}} = read_article(article.community, :post, article.innerId)
    assert id == fixture.id

    assert {:ok, %{views: ^expected, views_revision: ^expected}} =
             CMS.ArticleStats.fetch(:post, id)

    events =
      from(event in MetricEvent, where: event.article_id == ^id and event.metric == :article_view)

    assert Repo.aggregate(events, :count) == expected
  end

  defp request_view(conn, fixture) do
    {data, sample} = SqlCase.request(conn, "TrackArticleView", %{article: fixture.article})
    {Map.fetch!(data, "trackArticleView"), sample}
  end
end
