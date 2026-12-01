Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.AdminTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.CMS
  alias GroupherServer.Repo
  alias GroupherServer.Seed.GraphQLOperations
  import GroupherServer.Seed.TestSupport, only: [register: 2]

  @update File.read!(
            Path.expand("../../../sdk/gql/admin/update_community_admin_permissions.gql", __DIR__)
          )
  @remove File.read!(Path.expand("../../../sdk/gql/admin/remove_community_admin.gql", __DIR__))

  test "seed invitation retries its key and rejects different input" do
    {community, _, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    register(owner, "owner")
    register(subject, "editor")

    input = %{
      "by" => "owner",
      "to" => "editor",
      "community" => community.slug,
      "key" => "editor-invite",
      "permissions" => %{}
    }

    assert {:ok, first} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Invite.run("fixture-test", input)
             end)

    assert {:ok, second} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Invite.run("fixture-test", input)
             end)

    assert first.requestId == second.requestId

    assert {:ok, [%{id: request_id}]} = CMS.list_own_pending_community_admin_requests(owner)
    assert request_id == first.requestId
    assert {:ok, [%{id: ^request_id}]} = CMS.list_own_pending_community_admin_requests(subject)
    {:ok, outsider} = db_insert(:user)
    assert {:ok, []} = CMS.list_own_pending_community_admin_requests(outsider)
    assert {:ok, %{pending_requests: 1}} = GroupherServer.Seed.Cleanup.Run.report("fixture-test")

    accept = %{"alias" => "editor", "invite" => "editor-invite"}

    assert {:ok, accepted} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Accept.run("fixture-test", accept)
             end)

    assert {:ok, repeated} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Accept.run("fixture-test", accept)
             end)

    assert accepted.requestId == first.requestId
    assert repeated.requestId == first.requestId
    assert {:ok, []} = CMS.list_own_pending_community_admin_requests(owner)

    assert {:error, _} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Invite.run("fixture-test", %{
                 input
                 | "by" => "editor",
                   "to" => "owner",
                   "key" => "editor-forbidden"
               })
             end)

    change = %{
      "by" => "owner",
      "member" => "editor",
      "community" => community.slug,
      "key" => "update",
      "permissions" => %{}
    }

    change =
      Map.merge(change, %{
        "operation" => "admin.set-permissions",
        "alias" => "owner",
        "login" => owner.login
      })

    assert {:ok, %{variables: variables}} = GraphQLOperations.prepare("fixture-test", change)
    assert {:ok, %{variables: ^variables}} = GraphQLOperations.prepare("fixture-test", change)

    assert {:error, :local_test_key_conflict} =
             GraphQLOperations.prepare("fixture-test", Map.put(change, "revision", 99))

    updated = gq_mutation(simu_conn(:user, owner), @update, variables)
    assert ^updated = gq_mutation(simu_conn(:user, owner), @update, variables)
    assert updated["revision"] == variables["revision"] + 1

    stale =
      Map.merge(change, %{"key" => "stale-update", "revision" => variables["revision"]})

    assert {:ok, %{variables: stale_vars}} = GraphQLOperations.prepare("fixture-test", stale)
    assert %{"errors" => [_ | _]} = graphql_response(owner, @update, stale_vars)

    assert {:ok, %{variables: later_vars}} =
             GraphQLOperations.prepare("fixture-test", Map.put(change, "key", "update-again"))

    later = gq_mutation(simu_conn(:user, owner), @update, later_vars)
    assert later["revision"] == updated["revision"] + 1
    assert ^later = gq_mutation(simu_conn(:user, owner), @update, variables)

    removal = Map.merge(change, %{"operation" => "admin.remove", "key" => "remove"})
    assert {:ok, %{variables: removal_vars}} = GraphQLOperations.prepare("fixture-test", removal)
    assert true == gq_mutation(simu_conn(:user, owner), @remove, removal_vars)
    assert true == gq_mutation(simu_conn(:user, owner), @remove, removal_vars)

    assert %{"errors" => [%{"extensions" => %{"code" => code}} | _]} =
             graphql_response(owner, @update, variables)

    assert to_string(code) ==
             to_string(CMS.ErrorCat.code(CMS.ErrorCat.command_result_unavailable()))

    assert {:error, :local_test_key_conflict} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Invite.run("fixture-test", %{
                 input
                 | "permissions" => %{"dashboard.theme.update" => true}
               })
             end)
  end

  defp graphql_response(user, query, variables) do
    simu_conn(:user, user)
    |> post("/graphiql", query: query, variables: variables)
    |> json_response(200)
  end
end
