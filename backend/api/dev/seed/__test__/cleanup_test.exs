Code.require_file("seed_helper.exs", __DIR__)

defmodule GroupherServer.Seed.CleanupTest do
  use GroupherServer.TestMate, async: false
  alias GroupherServer.Accounts
  alias GroupherServer.CMS
  alias GroupherServer.Repo
  alias GroupherServer.LocalTestUsers
  alias GroupherServer.Accounts.Model.OauthProvider
  alias GroupherServer.CMS.Model.Article
  alias GroupherServer.CMS.Model.ArticleCoAuthorEvent
  alias GroupherServer.LocalTestUsers.Grants
  import GroupherServer.Seed.TestSupport, only: [register: 2]

  @permissions %{"article.read_draft" => true, "article.update" => true}

  test "clean refuses an account linked to another OAuth identity without closing it" do
    {:ok, user} = db_insert(:user)
    register(user, "linked")

    Repo.insert!(%OauthProvider{
      provider: "github",
      provider_id: "external-#{user.id}",
      user_id: user.id,
      public_ref: "oauth_" <> Ecto.UUID.generate()
    })

    assert {:ok, %{status: "blocked", blockers: ["unexpected_oauth_identity"]}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "linked")
  end

  test "clean refuses an identity whose public reference cannot prove ownership" do
    {:ok, user} = db_insert(:user)
    register(user, "legacy")
    binding = Repo.get_by!(OauthProvider, provider_id: "fixture-test/legacy")
    binding |> Ecto.Changeset.change(public_ref: "") |> Repo.update!()

    assert {:ok, %{status: "blocked", blockers: ["unexpected_oauth_identity"]}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "legacy")
  end

  test "owned Community membership checks require the owner and block foreign subscribers" do
    {:ok, owner} = db_insert(:user)
    {:ok, outsider} = db_insert(:user)
    register(owner, "owner")

    assert {:ok, created} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", %{
                 "owner" => "owner",
                 "slug" => "seed-membership-safety"
               })
             end)

    assert {:ok, false} = CMS.community_members_outside?(created.communityRef, [owner.id], owner)

    assert {:error, _} =
             CMS.community_members_outside?(created.communityRef, [owner.id], outsider)

    assert {:ok, _} =
             CMS.subscribe_to_community("seed-membership-safety", outsider, Ecto.UUID.generate())

    assert {:ok, true} = CMS.community_members_outside?(created.communityRef, [owner.id], owner)

    community = Repo.get_by!(CMS.Model.Community, ref: created.communityRef)

    assert {:error, :owned_community_has_foreign_members} =
             CMS.request_community_destruction(community, owner,
               command_id: Ecto.UUID.generate(),
               allowed_member_user_ids: [owner.id]
             )

    assert %{state: :active} =
             Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: community.id)

    assert {:ok, %{status: "blocked", blockers: blockers}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert "owned_community_has_foreign_members" in blockers
    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "owner")
  end

  test "cleanup retains an owned Community when its membership is no longer owner-readable" do
    {:ok, owner} = db_insert(:user)
    register(owner, "owner")

    assert {:ok, created} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", %{
                 "owner" => "owner",
                 "slug" => "seed-hidden-membership"
               })
             end)

    community = Repo.get_by!(CMS.Model.Community, ref: created.communityRef)
    lifecycle = Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: community.id)
    lifecycle |> Ecto.Changeset.change(state: :destroy) |> Repo.update!()

    assert {:error, _} = CMS.community_members_outside?(community.ref, [owner.id], owner)

    assert {:ok,
            %{
              status: "blocked",
              blockers: blockers,
              communities_retained: retained,
              communities_unavailable: unavailable
            }} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert "owned_community_unavailable" in blockers
    assert retained == []
    assert [%{communityId: id, owner: "owner"}] = unavailable
    assert id == community.id
    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "owner")
  end

  test "hidden Community memberships fail closed without sealing the run" do
    {community, _, _, owner} = mock_article(:post)
    register(owner, "owner")
    lifecycle = Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: community.id)
    lifecycle |> Ecto.Changeset.change(state: :destroy) |> Repo.update!()

    assert {:error, :permission_denied} = CMS.list_own_community_admin_memberships(owner)

    assert {:ok, %{status: "blocked", blockers: blockers}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert "admin_memberships_unavailable" in blockers
    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "owner")
  end

  test "cleanup blocks when a run Community has a different owner" do
    {:ok, owner} = db_insert(:user)
    {:ok, new_owner} = db_insert(:user)
    register(owner, "owner")

    assert {:ok, created} =
             Repo.transact_result(fn ->
               GroupherServer.Seed.Community.Create.run("fixture-test", %{
                 "owner" => "owner",
                 "slug" => "seed-transferred-owner"
               })
             end)

    community = Repo.get_by!(CMS.Model.Community, ref: created.communityRef)
    community |> Ecto.Changeset.change(user_id: new_owner.id) |> Repo.update!()

    assert {:ok, %{status: "blocked", blockers: blockers, communities_unavailable: unavailable}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert "owned_community_unavailable" in blockers
    assert [%{communityId: id, owner: "owner"}] = unavailable
    assert id == community.id

    assert %{state: :active} =
             Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: community.id)

    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "owner")
  end

  test "clean report is read-only; apply removes only run grants and retains shared community/content" do
    {community, public, _, owner} = mock_article(:post)
    {:ok, subject} = db_insert(:user)

    if root = Repo.get_by(GroupherServer.Passport.Model.GlobalPassport, user_id: owner.id) do
      Repo.delete!(root)
    end

    register(owner, "owner")
    register(subject, "editor")

    assert {:ok, _} =
             Repo.transact_result(fn ->
               Grants.configure("fixture-test", %{
                 "alias" => "owner",
                 "community" => community.slug,
                 "role" => "lord"
               })
             end)

    input = %{
      "alias" => "editor",
      "by" => "owner",
      "article" => public.id,
      "permissions" => @permissions
    }

    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)
    assert {:ok, plan} = GroupherServer.Seed.Cleanup.Run.report("fixture-test")
    assert plan.coauthors == 1
    assert plan.communities_to_archive == []
    assert GroupherServer.Seed.Run.user("fixture-test", "editor") |> elem(0) == :ok

    assert {:ok, %{status: "cleaned", coauthors: 0, admins: 1, admins_to_remove: 0}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert Repo.get!(CMS.Model.Community, community.id)
    assert Repo.get!(Article, public.id)
    assert Repo.get!(Accounts.Model.User, subject.id)

    assert Repo.get_by(ArticleCoAuthorEvent,
             article_id: public.id,
             subject_user_id: subject.id,
             type: :exit
           )

    assert {:error, :local_test_user_unavailable} =
             GroupherServer.Seed.Run.user("fixture-test", "editor")

    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
  end

  test "local lord initialization is scoped, idempotent and refuses ordinary Admin promotion" do
    {community, _, _, _} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    register(subject, "lord")
    input = %{"alias" => "lord", "community" => community.slug, "role" => "lord"}

    assert {:ok, %{isLord: true}} =
             Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)

    assert {:ok, %{isLord: true}} =
             Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)

    assert {:ok, facts} = CMS.Gate.PassportAccess.community_facts(subject.id, community.id)
    assert facts.is_lord
    assert facts.revision == 1
    assert {:ok, memberships} = LocalTestUsers.Communities.memberships(subject)
    assert length(memberships) == 1

    assert {:ok, [%{community_ref: ref, is_lord: true, member_id: member_id}]} =
             CMS.list_own_community_admin_memberships(subject)

    assert ref == community.ref
    assert is_integer(member_id)
    {:ok, outsider} = db_insert(:user)
    assert {:ok, []} = CMS.list_own_community_admin_memberships(outsider)
    assert {:error, :permission_denied} = CMS.list_own_community_admin_memberships(nil)

    {:ok, ordinary} = db_insert(:user)
    register(ordinary, "ordinary")

    member =
      Repo.insert!(
        CMS.Model.CommunityAdmin.changeset(%CMS.Model.CommunityAdmin{}, %{
          user_id: ordinary.id,
          community_id: community.id,
          permissions: %{}
        })
      )

    assert {:error, :local_test_refuses_implicit_lord_promotion} =
             Repo.transact_result(fn ->
               Grants.configure("fixture-test", %{input | "alias" => "ordinary"})
             end)

    refute Repo.get!(CMS.Model.CommunityAdmin, member.id).is_lord
  end

  test "cleanup removes a newly granted lord only once" do
    {community, _, _, _} = mock_article(:post)
    {:ok, subject} = db_insert(:user)
    register(subject, "lord")
    input = %{"alias" => "lord", "community" => community.slug, "role" => "lord"}

    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)
    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)

    member =
      Repo.get_by!(CMS.Model.CommunityAdmin, user_id: subject.id, community_id: community.id)

    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
    refute Repo.get(CMS.Model.CommunityAdmin, member.id)
    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
  end

  test "cleanup restores the original global grant" do
    {:ok, subject} = db_insert(:user)
    register(subject, "global")

    before =
      Repo.insert!(
        GroupherServer.Passport.Model.GlobalPassport.changeset(
          %GroupherServer.Passport.Model.GlobalPassport{},
          %{
            user_id: subject.id,
            permissions: %{},
            revision: 1
          }
        )
      )

    input = %{
      "alias" => "global",
      "scope" => "global",
      "permissions" => %{"review.platform.read" => true}
    }

    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)
    updated = Repo.get!(GroupherServer.Passport.Model.GlobalPassport, before.id)
    assert updated.permissions["review.platform.read"]
    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
    assert Repo.get!(GroupherServer.Passport.Model.GlobalPassport, before.id).permissions == %{}
    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
  end

  test "cleanup removes a newly created global grant once" do
    {:ok, subject} = db_insert(:user)
    register(subject, "global")

    input = %{
      "alias" => "global",
      "scope" => "global",
      "permissions" => %{"review.platform.read" => true}
    }

    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)
    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)
    assert Repo.get_by(GroupherServer.Passport.Model.GlobalPassport, user_id: subject.id)
    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
    refute Repo.get_by(GroupherServer.Passport.Model.GlobalPassport, user_id: subject.id)
    assert {:ok, %{status: "cleaned"}} = GroupherServer.Seed.Cleanup.Run.apply("fixture-test")
  end

  test "cleanup blocks when a global grant was modified after the fixture grant" do
    {:ok, subject} = db_insert(:user)
    register(subject, "global")

    input = %{
      "alias" => "global",
      "scope" => "global",
      "permissions" => %{"review.platform.read" => true}
    }

    assert {:ok, _} = Repo.transact_result(fn -> Grants.configure("fixture-test", input) end)
    grant = Repo.get_by!(GroupherServer.Passport.Model.GlobalPassport, user_id: subject.id)
    grant |> Ecto.Changeset.change(revision: grant.revision + 1) |> Repo.update!()

    assert {:ok, %{status: "blocked", blockers: blockers}} =
             GroupherServer.Seed.Cleanup.Run.apply("fixture-test")

    assert "global_grant_provenance_unknown" in blockers
    assert {:ok, _, _} = GroupherServer.Seed.Run.user("fixture-test", "global")
  end
end
