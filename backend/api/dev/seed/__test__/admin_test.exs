Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.AdminTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.CMS
  alias GroupherServer.Repo
  import GroupherServer.Seed.TestSupport, only: [register: 2]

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

    assert {:ok, updated} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.SetPermissions.run("fixture-test", change)
             end)

    assert {:ok, replayed} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.SetPermissions.run("fixture-test", change)
             end)

    assert updated.member_id == replayed.member_id
    assert {:ok, _json} = Jason.encode(updated)
    assert updated.revision == replayed.revision
    assert replayed.subsequent_update == false
    second_change = Map.put(change, "key", "update-again")

    assert {:ok, later} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.SetPermissions.run(
                 "fixture-test",
                 second_change
               )
             end)

    assert {:ok, old_key} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.SetPermissions.run("fixture-test", change)
             end)

    assert old_key.revision == later.revision
    assert old_key.subsequent_update
    removal = Map.put(change, "key", "remove")

    assert {:ok, true} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Remove.run("fixture-test", removal)
             end)

    assert {:error, %ErrorCat.Error{reason: :command_result_unavailable}} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.SetPermissions.run("fixture-test", change)
             end)

    assert {:ok, true} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Remove.run("fixture-test", removal)
             end)

    assert {:error, :local_test_key_conflict} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Admin.Invite.run("fixture-test", %{
                 input
                 | "permissions" => %{"dashboard.theme.update" => true}
               })
             end)
  end
end
