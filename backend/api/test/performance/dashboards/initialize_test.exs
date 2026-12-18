Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.DashboardInitializeTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase
  alias Test.ArticleContentFixture

  @moduletag :performance
  @tag scenario_case: "dashboard.initialize/signed-in-shell"
  test "loads the two GraphQL operations used by the signed-in Dashboard shell" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = ArticleContentFixture.community(owner)
    conn = simu_conn(:user, owner)

    {community_data, community_sample} =
      SqlCase.request(conn, "Community", %{
        slug: community.slug,
        incViews: false,
        userHasLogin: true
      })

    assert %{"community" => %{"slug" => slug, "dashboard" => dashboard}} = community_data
    assert slug == community.slug
    assert is_map(dashboard["baseInfo"])
    assert is_integer(dashboard["pagiRevision"])

    {session_data, session_sample} = SqlCase.request(conn, "SessionState", %{})
    assert %{"sessionState" => %{"isValid" => true, "user" => %{"login" => login}}} = session_data
    assert login == owner.login

    key = "dashboard.initialize/signed-in-shell"
    SqlCase.publish(key, community_sample, %{identity: "owner", operation: "Community"})
    SqlCase.publish(key, session_sample, %{identity: "owner", operation: "SessionState"})
  end
end
