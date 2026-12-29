defmodule GroupherServer.Test.Subs.PrivateMembership do
  @moduledoc """
  对接真实 CMS 成员实例，验证待确认资格与已确认历史的授权边界。
  此用例只提供成员发生，未接私有 Post 发布或实际消息。
  """

  use GroupherServer.TestMate, async: false

  alias GroupherServer.{CMS, Repo, Subs}
  alias CMS.Communities.MembershipProof

  setup do
    for key <- [:isolated_membership_proof, :subs_community_commands] do
      old = Application.fetch_env(:groupher_server, key)
      Application.put_env(:groupher_server, key, true)

      on_exit(fn ->
        case old do
          {:ok, value} -> Application.put_env(:groupher_server, key, value)
          :error -> Application.delete_env(:groupher_server, key)
        end
      end)
    end

    {:ok, owner} = db_insert(:user)
    {:ok, member} = db_insert(:user)
    {:ok, site} = mock_community(owner)

    assert {:ok, _} =
             Repo.transact_result(fn -> MembershipProof.open_in_transaction(site, owner) end)

    assert {:ok, %{current: choice}} =
             Subs.update_community(site, member, Ecto.UUID.generate(), %{
               action: :select,
               subscription_id: 0,
               revision: 0
             })

    %{site: site, owner: owner, member: member, choice: choice}
  end

  test "原成员凭据仅在原发生有效，重入只重新授权已确认历史", f do
    id = f.member.id
    original = Ecto.UUID.generate()
    newer = Ecto.UUID.generate()

    assert {:ok, first} = change(f, 0, {:grant, id})
    assert {:ok, _} = change(f, 1, {:occurrence, original})

    proof = %{
      community_ref: f.site.ref,
      rule_boundary: f.choice.boundary,
      post_generation: f.choice.post_generation,
      post_enabled_from_boundary: f.choice.module_start
    }

    assert {:ok, %{^id => %{status: :eligible, membership_id: first_id}}} =
             verify(f, original, first.id)

    assert first_id == first.id
    assert {:ok, :eligible} = authorize(f, original, first.id, proof)
    assert {:ok, _} = change(f, 2, {:revoke, id, first.id})
    assert {:ok, %{^id => %{status: :not_member}}} = current(f)
    assert {:ok, second} = change(f, 3, {:grant, id})
    assert second.id != first.id
    assert {:ok, _} = change(f, 4, {:occurrence, newer})

    assert {:ok, :terminated} = authorize(f, original, first.id, proof)
    assert {:ok, :unverified} = authorize(f, original, second.id, proof)
    assert {:ok, :eligible} = authorize(f, newer, second.id, proof)

    assert {:ok, %{^id => %{status: :terminated, membership_id: ^first_id}}} =
             verify(f, original, first.id)

    assert {:ok, %{^id => %{status: :unverified}}} = verify(f, original, second.id)

    assert {:ok, %{^id => %{status: :eligible, membership_id: second_id}}} =
             verify(f, newer, second.id)

    assert second_id == second.id
    assert {:ok, %{^id => %{status: :eligible, membership_id: ^second_id}}} = current(f)
    assert {:error, :membership_grant_conflict} = change(f, 5, {:grant, f.owner.id})
  end

  defp authorize(f, occurrence, membership, proof) do
    Repo.transact_result(fn ->
      with {:ok, facts} <-
             CMS.verify_isolated_memberships(f.site, occurrence, %{f.member.id => membership}),
           {:ok, current} <- Subs.Query.current(f.site.ref, f.member.id),
           true <- Subs.Policy.eligible?(current, proof) do
        {:ok, facts[f.member.id].status}
      else
        false -> {:ok, :terminated}
        {:error, _} = error -> error
      end
    end)
  end

  defp change(f, expected, action) do
    key = {Ecto.UUID.generate(), Ecto.UUID.generate()}

    Repo.transact_result(fn ->
      MembershipProof.change_in_transaction(f.site, f.owner, key, expected, action)
    end)
  end

  defp verify(f, occurrence, membership) do
    Repo.transact_result(fn ->
      CMS.verify_isolated_memberships(f.site, occurrence, %{f.member.id => membership})
    end)
  end

  defp current(f) do
    Repo.transact_result(fn -> CMS.current_isolated_memberships(f.site, [f.member.id]) end)
  end
end
