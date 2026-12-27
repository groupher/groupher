defmodule GroupherServer.Test.CMS.Communities.MembershipProofConcurrencyTest do
  @moduledoc """
  在专属测试库中验证两条独立连接的成员授权顺序。

      第一事务持锁 -> 第二事务等待 -> 提交或回滚 -> 重读原实例
  """

  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Communities.MembershipProof
  alias CMS.Model.MembershipProof.{Domain, Entry}

  @moduletag :committed
  @moduletag skip: System.get_env("TEST_REF_ISOLATED") != "1"

  setup do
    key = :isolated_membership_proof
    original = Application.fetch_env(:groupher_server, key)
    Application.put_env(:groupher_server, key, true)

    on_exit(fn ->
      case original do
        {:ok, value} -> Application.put_env(:groupher_server, key, value)
        :error -> Application.delete_env(:groupher_server, key)
      end
    end)

    Sandbox.unboxed_run(Repo, fn ->
      {:ok, actor} = db_insert(:user)
      {:ok, member} = db_insert(:user)
      {:ok, site} = mock_community(actor)

      on_exit(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.delete_all(from(e in Entry, where: e.community_id == ^site.id))
          Repo.delete_all(from(d in Domain, where: d.community_id == ^site.id))
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
        end)
      end)

      {:ok, _} = Repo.transact_result(fn -> MembershipProof.open_in_transaction(site, actor) end)
      %{site: site, actor: actor, user: member.id}
    end)
  end

  test "并发授予同一普通成员只提交一个开放实例", f do
    first = fn -> change(f, 0, {:grant, f.user}) end
    assert {{:ok, grant}, {:error, :membership_boundary_conflict}} = race(first, first)

    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.get!(Domain, f.site.id).boundary == 1
      assert [^grant] = Repo.all(from(e in Entry, where: e.community_id == ^f.site.id))
    end)
  end

  test "退出重入提交后，等待中的原投递只见终止", f do
    {grant, occurrence} = source(f)

    first = fn ->
      {:ok, _} = change(f, 2, {:revoke, f.user, grant.id})
      change(f, 3, {:grant, f.user})
    end

    second = fn -> CMS.verify_isolated_memberships(f.site, occurrence, %{f.user => grant.id}) end
    assert {{:ok, replacement}, {:ok, facts}} = race(first, second)
    assert replacement.id != grant.id
    assert facts[f.user] == %{status: :terminated, membership_id: grant.id}
  end

  test "退出回滚后，等待中的原投递保持连续", f do
    {grant, occurrence} = source(f)
    first = fn -> change(f, 2, {:revoke, f.user, grant.id}) end
    second = fn -> CMS.verify_isolated_memberships(f.site, occurrence, %{f.user => grant.id}) end
    assert {{:error, :rollback}, {:ok, facts}} = race(first, second, :rollback)
    assert facts[f.user] == %{status: :eligible, membership_id: grant.id}
  end

  defp source(f) do
    occurrence = Ecto.UUID.generate()

    Sandbox.unboxed_run(Repo, fn ->
      assert {:ok, grant} =
               Repo.transact_result(fn ->
                 {:ok, grant} = change(f, 0, {:grant, f.user})
                 {:ok, _} = change(f, 1, {:occurrence, occurrence})
                 {:ok, grant}
               end)

      {grant, occurrence}
    end)
  end

  defp change(f, boundary, action) do
    key = {Ecto.UUID.generate(), Ecto.UUID.generate()}
    MembershipProof.change_in_transaction(f.site, f.actor, key, boundary, action)
  end

  defp race(first, second, outcome \\ :commit) do
    parent = self()

    holder =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            {:ok, result} = first.()
            send(parent, {:locked, backend_pid()})

            receive do
              :release when outcome == :commit -> {:ok, result}
              :release -> {:error, :rollback}
            after
              10_000 -> {:error, :timeout}
            end
          end)
        end)
      end)

    assert_receive {:locked, first_pid}, 5_000

    waiter =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            send(parent, {:waiting, backend_pid()})
            second.()
          end)
        end)
      end)

    try do
      assert_receive {:waiting, second_pid}, 5_000
      refute first_pid == second_pid
      assert blocked_by?(second_pid, first_pid)
    after
      send(holder.pid, :release)
    end

    {Task.await(holder, 10_000), Task.await(waiter, 10_000)}
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp blocked_by?(waiter, holder) do
    Sandbox.unboxed_run(Repo, fn ->
      Enum.any?(1..80, fn _ ->
        blocked =
          Repo.exists?(
            from(a in "pg_stat_activity",
              where: a.pid == ^waiter and fragment("? = ANY(pg_blocking_pids(?))", ^holder, a.pid)
            )
          )

        if not blocked, do: Process.sleep(15)
        blocked
      end)
    end)
  end
end
