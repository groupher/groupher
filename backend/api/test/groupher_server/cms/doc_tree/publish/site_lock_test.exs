defmodule GroupherServer.Test.CMS.DocTree.Publish.SiteLockTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{Accounts, CMS, Repo}
  alias CMS.DocTree.Publish.SiteLock
  alias CMS.Model.{Community, DocsCollection, DocsCollectionSetting}

  setup do
    {:ok, {site, other}} =
      Sandbox.unboxed_run(Repo, fn ->
        Repo.transaction(fn ->
          # 账号禁止物理删除，跨连接测试复用固定账号，每次只创建独立社区和集合。
          login = "docs_site_lock_test"

          Repo.insert!(%Accounts.Model.User{login: login, avatar: "race.png"},
            on_conflict: :nothing,
            conflict_target: :login
          )

          owner = Repo.get_by!(Accounts.Model.User, login: login)
          slug = "lock-#{Ecto.UUID.generate()}"

          community =
            Repo.insert!(%Community{
              user_id: owner.id,
              title: slug,
              slug: slug,
              desc: slug,
              logo: "race.png"
            })

          {:ok, site} = CMS.Docs.Collections.ensure_default(community)
          {:ok, other} = CMS.Docs.Collections.create(community, %{title: "Other", slug: "other"})
          {site, other}
        end)
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        assert {:ok, _} =
                 Repo.transaction(fn ->
                   Repo.delete!(Repo.get!(DocsCollectionSetting, site.id))
                   Repo.delete!(Repo.get!(DocsCollection, other.docs_collection_id))
                   Repo.delete!(Repo.get!(DocsCollection, site.docs_collection_id))
                   Repo.delete!(Repo.get!(Community, site.id))
                 end)
      end)
    end)

    %{site: site, other: other}
  end

  test "同一集合串行等待，其他集合独立执行，回滚后释放锁", %{site: site, other: other} do
    parent = self()

    assert {:error, :transaction_required} =
             Sandbox.unboxed_run(Repo, fn -> SiteLock.acquire(site) end)

    first =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            assert {:ok, :acquired} = SiteLock.acquire(site)
            send(parent, {:locked, self()})

            receive do
              :finish -> Repo.rollback(:expected)
            after
              10_000 -> Repo.rollback(:timeout)
            end
          end)
        end)
      end)

    assert_receive {:locked, first_pid}, 10_000

    second =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transaction(fn ->
            send(parent, :attempting)
            SiteLock.acquire(site)
          end)
        end)
      end)

    assert_receive :attempting, 10_000
    assert Task.yield(second, 100) == nil

    assert {:ok, {:ok, :acquired}} =
             Sandbox.unboxed_run(Repo, fn ->
               Repo.transaction(fn -> SiteLock.acquire(other) end)
             end)

    send(first_pid, :finish)
    assert {:error, :expected} = Task.await(first, 10_000)
    assert {:ok, {:ok, :acquired}} = Task.await(second, 10_000)
  end
end
