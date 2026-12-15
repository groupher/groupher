Code.require_file("../../__test__/seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.CasesTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.CMS
  alias GroupherServer.Repo
  import GroupherServer.Seed.TestSupport, only: [register: 2]

  test "theme scenario can be repeated without creating duplicate resources" do
    {:ok, owner} = db_insert(:user)
    {:ok, editor} = db_insert(:user)
    {:ok, limited} = db_insert(:user)
    register(owner, "owner")
    register(editor, "editor")
    register(limited, "limited")

    assert {:ok, first} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Cases.ThemeEditPermission.run("fixture-test", %{
                 "community" => "seed-theme-scenario"
               })
             end)

    assert {:ok, second} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Cases.ThemeEditPermission.run("fixture-test", %{
                 "community" => "seed-theme-scenario"
               })
             end)

    assert first.community.communityRef == second.community.communityRef
    assert first.editor_invite.requestId == second.editor_invite.requestId
    assert first.limited_invite.requestId == second.limited_invite.requestId
    community = Repo.get_by!(CMS.Model.Community, slug: "seed-theme-scenario")
    assert {:ok, editor_facts} = CMS.Gate.PassportAccess.community_facts(editor.id, community.id)

    assert {:ok, limited_facts} =
             CMS.Gate.PassportAccess.community_facts(limited.id, community.id)

    assert editor_facts.permissions["dashboard.theme.update"]
    refute limited_facts.permissions["dashboard.theme.update"]
  end

  test "invitation cases distinguish a pending invitation from an accepted administrator" do
    {:ok, owner} = db_insert(:user)
    {:ok, invitee} = db_insert(:user)
    register(owner, "owner")
    register(invitee, "invitee")
    input = %{"community" => "seed-invitation-case"}

    run = fn state ->
      Repo.transact_result(fn ->
        GroupherServer.Seed.Cases.AdminInvitation.run("fixture-test", input, state)
      end)
    end

    assert {:ok, pending} = run.(:pending)
    assert pending.invitation.status == "pending"
    assert {:ok, repeated} = run.(:pending)
    assert repeated.invitation.requestId == pending.invitation.requestId
    assert {:ok, accepted} = run.(:accepted)
    assert accepted.invitation.requestId == pending.invitation.requestId
    assert {:ok, accepted_again} = run.(:accepted)
    assert accepted_again.invitation.requestId == accepted.invitation.requestId
    assert {:error, :local_test_case_state_conflict} = run.(:pending)
  end
end
