defmodule GroupherServer.Test.CMS.Communities.MembershipProofTest do
  @moduledoc """
  隔离成员证明，不改变社区可见性或消息入口。

      加入 -> 发生 -> 退出 -> 重入 -> 旧任务迟到
  """

  use GroupherServer.TestMate, async: false

  import Ecto.Query
  alias GroupherServer.CMS
  alias CMS.Communities.{Lifecycle, MembershipProof}
  alias CMS.Model.CommunityAdmin
  alias CMS.Model.MembershipProof.{Domain, Entry}

  setup do
    key = :isolated_membership_proof
    previous = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    {:ok, owner} = db_insert(:user)
    {:ok, member} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    assert site.user_id == owner.id

    assert %CommunityAdmin{is_lord: true} =
             Repo.get_by!(CommunityAdmin, community_id: site.id, user_id: owner.id)

    {:ok, domain} =
      Repo.transact_result(fn -> MembershipProof.open_in_transaction(site, owner) end)

    %{site: site, owner: owner, user: member.id, other: other, domain: domain}
  end

  test "同一事务内反序消费只认发生边界，M1 原始回放不能复活", f do
    key = key()
    original = Ecto.UUID.generate()
    later = Ecto.UUID.generate()
    user = f.user

    assert {:ok, {first, second}} =
             Repo.transact_result(fn ->
               {:ok, first} = change(f, 0, {:grant, user}, key)
               {:ok, _} = change(f, 1, {:occurrence, original})

               assert {:ok, %{^user => %{status: :eligible, membership_id: id}}} =
                        CMS.verify_isolated_memberships(f.site, original, %{user => first.id})

               assert id == first.id

               {:ok, _} = change(f, 2, {:revoke, user, first.id})

               assert {:ok, %{^user => %{status: :not_member}}} =
                        CMS.current_isolated_memberships(f.site, [user])

               {:ok, second} = change(f, 3, {:grant, user})
               {:ok, _} = change(f, 4, {:occurrence, later})
               {:ok, {first, second}}
             end)

    assert second.id != first.id
    assert {:ok, ^first} = change(f, 0, {:grant, user}, key)
    assert {:error, :membership_operation_conflict} = change(f, 0, {:grant, f.other.id}, key)
    assert {:error, :membership_revoke_conflict} = change(f, 5, {:revoke, user, first.id})
    assert {:error, :membership_grant_conflict} = change(f, 5, {:grant, user})

    assert {:ok, %{^user => %{status: :eligible, membership_id: id}}} =
             verify(f, later, second.id)

    assert id == second.id

    assert {:ok, %{^user => %{status: :terminated, membership_id: id}}} =
             verify(f, original, first.id)

    assert id == first.id
    assert {:ok, %{^user => %{status: :unverified}}} = verify(f, original, second.id)

    assert {:ok, %{^user => %{status: :eligible, membership_id: id}}} =
             Repo.transact_result(fn -> CMS.current_isolated_memberships(f.site, [user]) end)

    assert id == second.id
    assert Repo.get!(Domain, f.site.id).boundary == 5
  end

  test "读权限、订阅关系和管理员不能充当普通成员，撤销必须重验原操作人", f do
    assert {:ok, _} = CMS.Communities.Subscriptions.Setup.subscribe(f.site, f.other)
    ids = [f.other.id, f.owner.id]

    assert {:ok, facts} =
             Repo.transact_result(fn -> CMS.current_isolated_memberships(f.site, ids) end)

    assert Enum.all?(facts, fn {_, fact} -> fact.status == :not_member end)
    assert {:error, :membership_grant_conflict} = change(f, 0, {:grant, f.owner.id})

    assert {:error, :membership_authority_required} =
             change(%{f | owner: f.other}, 0, {:grant, f.user})

    assert {:ok, first} = change(f, 0, {:grant, f.user})
    assert first.actor_id == f.owner.id
    assert first.authority_id == f.domain.authority_id
    assert first.authority_revision == f.domain.authority_revision

    assert {:error, :membership_authority_required} =
             change(%{f | owner: f.other}, 1, {:revoke, f.user, first.id})

    authority = Repo.get!(CommunityAdmin, first.authority_id)
    Repo.update!(Ecto.Changeset.change(authority, is_lord: false))
    assert {:error, :membership_authority_required} = change(f, 1, {:revoke, f.user, first.id})
    assert Repo.get!(Domain, f.site.id).boundary == 1
  end

  test "同一来源及操作可跨域，原实例不可借用，同域分步和重放固定意图", f do
    {:ok, other} = mock_community(f.owner)
    user = f.user
    second = %{f | site: other}
    {:ok, _} = Repo.transact_result(fn -> MembershipProof.open_in_transaction(other, f.owner) end)
    {operation, _} = key()
    grant_key = {operation, Ecto.UUID.generate()}
    source_key = {operation, Ecto.UUID.generate()}
    source = Ecto.UUID.generate()
    assert {:ok, first} = change(f, 0, {:grant, f.user}, grant_key)
    assert {:ok, second_grant} = change(second, 0, {:grant, f.user}, grant_key)
    assert {:ok, _} = change(f, 1, {:occurrence, source}, source_key)
    assert {:ok, _} = change(second, 1, {:occurrence, source}, source_key)
    assert {:error, :membership_operation_conflict} = change(f, 2, {:occurrence, source})
    assert {:error, :membership_revoke_conflict} = change(second, 2, {:revoke, f.user, first.id})
    assert {:error, :membership_revoke_conflict} = change(f, 2, {:revoke, f.other.id, first.id})
    assert {:ok, %{^user => %{status: :unverified}}} = verify(second, source, first.id)
    assert {:ok, %{^user => %{status: :eligible}}} = verify(second, source, second_grant.id)
    assert {:error, :unknown_occurrence} = verify(f, Ecto.UUID.generate(), first.id)

    assert {:error, :unknown_domain} =
             verify(%{f | site: %{f.site | ref: other.ref}}, source, first.id)
  end

  test "授权与发生一起回滚，缺证拒绝，恢复可读不改变原资格", f do
    source = Ecto.UUID.generate()
    user = f.user

    assert {:error, :rollback} =
             Repo.transact_result(fn ->
               {:ok, _} = change(f, 0, {:grant, user})
               {:ok, _} = change(f, 1, {:occurrence, source})
               {:error, :rollback}
             end)

    assert Repo.get!(Domain, f.site.id).boundary == 0

    assert {:error, :unknown_occurrence} =
             Repo.transact_result(fn ->
               CMS.discover_isolated_memberships(f.site, source, [user])
             end)

    assert {:ok, first} = change(f, 0, {:grant, user})
    assert {:ok, _} = change(f, 1, {:occurrence, source})

    assert {:ok, _} =
             Lifecycle.apply_blocker(
               f.site.slug,
               %{blocker_type: :moderation_suspend, cause_code: "membership"},
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, %{^user => %{status: :unavailable}}} = verify(f, source, first.id)

    assert {:ok, _} =
             Lifecycle.release_blocker(f.site.slug, :moderation_suspend, nil,
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, %{^user => %{status: :eligible}}} = verify(f, source, first.id)
    assert {:error, :invalid_membership_proof} = verify(f, source, nil)
  end

  test "发生前无成员，后来加入不能追认，批量核验保持其他原成员", f do
    user = f.user
    other = f.other.id
    source = Ecto.UUID.generate()
    assert {:ok, first} = change(f, 0, {:grant, other})
    assert {:ok, _} = change(f, 1, {:occurrence, source})
    assert {:ok, _} = change(f, 2, {:grant, user})

    assert {:ok,
            %{^user => %{status: :not_member}, ^other => %{status: :eligible, membership_id: id}}} =
             Repo.transact_result(fn ->
               CMS.discover_isolated_memberships(f.site, source, [user, other])
             end)

    assert id == first.id

    assert {:error, :invalid_membership_proof} =
             Repo.transact_result(fn ->
               CMS.discover_isolated_memberships(f.site, source, [user, user])
             end)

    assert {:error, :membership_boundary_conflict} = change(f, 1, {:grant, user})
    refute Repo.exists?(from(e in Entry, where: e.community_id == ^f.site.id and e.boundary > 3))
  end

  defp change(f, boundary, intent, key \\ key()) do
    Repo.transact_result(fn ->
      MembershipProof.change_in_transaction(f.site, f.owner, key, boundary, intent)
    end)
  end

  defp verify(f, source, membership_id) do
    Repo.transact_result(fn ->
      CMS.verify_isolated_memberships(f.site, source, %{f.user => membership_id})
    end)
  end

  defp key, do: {Ecto.UUID.generate(), Ecto.UUID.generate()}
end
