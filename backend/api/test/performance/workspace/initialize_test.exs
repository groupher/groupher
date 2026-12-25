Code.require_file("../support/sql_case.exs", __DIR__)

defmodule GroupherServer.Performance.WorkspaceInitializeTest do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.Performance
  alias Performance.SqlCase
  alias Test.ArticleContentFixture

  @moduletag :performance
  @tag scenario_case: "workspace.initialize/signed-in-shell"
  test "admits the signed-in Workspace owner before loading the public shell projection" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = ArticleContentFixture.community(owner)
    conn = simu_conn(:user, owner)

    {admission, admission_sample} =
      SqlCase.request(conn, "WorkspaceAdmission", %{slug: community.slug})

    assert %{
             "community" => %{"ref" => ref},
             "currentGlobalPassport" => %{"isRoot" => false},
             "sessionState" => %{"isValid" => true, "user" => %{"login" => login}}
           } = admission

    assert login == owner.login

    {membership, membership_sample} =
      SqlCase.request(conn, "CurrentCommunityGateFacts", %{communityRef: ref})

    assert %{"currentCommunityAdmin" => %{"isLord" => true}} = membership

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

    key = "workspace.initialize/signed-in-shell"
    SqlCase.publish(key, admission_sample, %{identity: "owner", operation: "WorkspaceAdmission"})

    SqlCase.publish(key, membership_sample, %{
      identity: "owner",
      operation: "CurrentCommunityGateFacts"
    })

    SqlCase.publish(key, community_sample, %{identity: "owner", operation: "Community"})
  end
end
