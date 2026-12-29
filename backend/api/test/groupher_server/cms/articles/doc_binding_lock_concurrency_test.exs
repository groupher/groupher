defmodule GroupherServer.Test.CMS.Articles.DocBindingLockConcurrencyTest do
  @moduledoc false
  use ExUnit.Case, async: false
  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.{BindingInstances, BindingPersist, BindingTrashPersist, MutationLock}
  alias CMS.Model.{Article, ArticleBinding, CommunityAdmin, CommunityLifecycle}

  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @tag timeout: 60_000
  test "cross-site Doc binding changes are rechecked under the stable parent advisory lock" do
    Sandbox.unboxed_run(Repo, fn ->
      {x, public, _, actor} = mock_article(:post)
      {:ok, y} = mock_community(actor)
      post = Repo.get!(Article, public.id)

      {:ok, doc} =
        Repo.transaction(fn ->
          doc =
            Repo.insert!(
              Article.changeset(%Article{}, %{thread: :doc, author_id: post.author_id})
            )

          binding =
            Repo.insert!(
              ArticleBinding.changeset(%ArticleBinding{}, %{
                article_id: doc.id,
                community_id: x.id
              })
            )

          assert {:ok, _} = BindingInstances.open_in_transaction(binding, Ecto.UUID.generate())

          doc
        end)

      parent = self()

      try do
        holder =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.transaction(fn ->
                assert {:ok, :pass} = MutationLock.admit([doc.id], [x.id, y.id], :exclusive)
                send(parent, {:locked, self(), backend_pid()})

                receive do
                  :insert ->
                    binding =
                      Repo.insert!(
                        ArticleBinding.changeset(%ArticleBinding{}, %{
                          article_id: doc.id,
                          community_id: y.id
                        })
                      )

                    assert {:ok, _} =
                             BindingInstances.open_in_transaction(binding, Ecto.UUID.generate())

                    :inserted
                after
                  10_000 -> Repo.rollback(:timeout)
                end
              end)
            end)
          end)

        assert_receive {:locked, holder_pid, holder_db}, 10_000

        writer =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.checkout(fn ->
                send(parent, {:waiting, backend_pid()})
                MutationLock.transact_article(x, doc, fn -> {:ok, :written} end)
              end)
            end)
          end)

        assert MutationLock.key(x, :doc, doc.id) == "article_lifecycle:#{doc.id}"
        assert MutationLock.key(x, :doc, doc.id) == MutationLock.key(y, :doc, doc.id)
        assert_receive {:waiting, waiter_db}, 10_000
        refute holder_db == waiter_db

        assert wait_for_lock(holder_db, waiter_db, "ExclusiveLock")

        send(holder_pid, :insert)
        assert {:ok, :inserted} = Task.await(holder, 10_000)
        assert {:error, %{reason: :community_admission_changed}} = Task.await(writer, 10_000)
      after
        Repo.transaction(fn ->
          Repo.update_all(from(l in CommunityLifecycle, where: l.community_id in ^[x.id, y.id]),
            set: [state: :destroy]
          )

          bindings = Repo.all(from(b in ArticleBinding, where: b.article_id == ^doc.id))

          assert {:ok, :closed} =
                   BindingInstances.close_for_purge_in_transaction(bindings, Ecto.UUID.generate())

          Repo.delete_all(from(b in ArticleBinding, where: b.article_id == ^doc.id))

          Repo.delete_all(
            from(o in CMS.Model.ArticleHistoryOwner, where: o.article_id == ^doc.id)
          )

          Repo.delete!(doc)
        end)

        Repo.delete_all(from(m in CommunityAdmin, where: m.community_id in ^[x.id, y.id]))
        CMS.Seeds.FullCommunity.delete(y.slug)
        CMS.Seeds.FullCommunity.delete(x.slug)
      end
    end)
  end

  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  @tag timeout: 60_000
  test "a binding change waits only for readers on its own community" do
    Sandbox.unboxed_run(Repo, fn ->
      {x, public, _, actor} = mock_article(:post)
      {:ok, y} = mock_community(actor)
      post = Repo.get!(Article, public.id)
      parent = self()

      try do
        assert {:ok, _} =
                 Repo.transact(fn -> BindingPersist.mirror(post, y, Ecto.UUID.generate()) end)

        reader =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.transact(fn ->
                assert {:ok, :pass} = MutationLock.admit([post.id], [x.id], :shared)
                send(parent, {:reader, self(), backend_pid()})

                receive do
                  :release -> {:ok, :released}
                after
                  10_000 -> {:error, :timeout}
                end
              end)
            end)
          end)

        assert_receive {:reader, pid, reader_db}, 10_000

        assert {:ok, :done} =
                 Repo.transact(fn -> BindingPersist.unmirror(post, y, Ecto.UUID.generate()) end)

        hide =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              Repo.transact(fn ->
                send(parent, {:writer, backend_pid()})
                BindingTrashPersist.hide(post, x, actor)
              end)
            end)
          end)

        assert_receive {:writer, writer_db}, 10_000
        assert wait_for_lock(reader_db, writer_db, "ShareLock")
        send(pid, :release)
        assert {:ok, :released} = Task.await(reader, 10_000)
        assert {:ok, %{changed?: true}} = Task.await(hide, 10_000)
      after
        Repo.delete_all(from(t in CMS.Model.ArticleBindingTrash, where: t.article_id == ^post.id))
        CMS.Seeds.FullCommunity.delete(y.slug)
        CMS.Seeds.FullCommunity.delete(x.slug)
      end
    end)
  end

  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  test "publication can ensure its binding while a local writer waits on its parent" do
    Sandbox.unboxed_run(Repo, fn ->
      {community, public, _, _actor} = mock_article(:post)
      post = Repo.get!(Article, public.id)
      parent = self()

      try do
        assert {:ok, writer} =
                 Repo.transact(fn ->
                   assert {:ok, :pass} = MutationLock.admit([post.id], [community.id], :exclusive)
                   holder = backend_pid()

                   writer =
                     Task.async(fn ->
                       Sandbox.unboxed_run(Repo, fn ->
                         Repo.transact(fn ->
                           send(parent, {:attempt, backend_pid()})
                           MutationLock.admit([post.id], [community.id], :binding_write)
                         end)
                       end)
                     end)

                   assert_receive {:attempt, waiter}, 10_000
                   assert wait_for_lock(holder, waiter, "ExclusiveLock", "ShareLock")
                   assert {:ok, _} = BindingPersist.ensure_binding(post, community)
                   {:ok, writer}
                 end)

        assert {:ok, :pass} = Task.await(writer, 10_000)
      after
        CMS.Seeds.FullCommunity.delete(community.slug)
      end
    end)
  end

  defp wait_for_lock(holder, waiter, held_mode, requested_mode \\ "ExclusiveLock") do
    Enum.any?(1..100, fn _ ->
      if waiting_on_advisory?(holder, waiter, held_mode, requested_mode) do
        true
      else
        Process.sleep(20)
        false
      end
    end)
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end

  defp waiting_on_advisory?(holder, waiter, held_mode, requested_mode) do
    Repo.exists?(
      from(w in "pg_locks",
        join: h in "pg_locks",
        on:
          w.database == h.database and w.classid == h.classid and w.objid == h.objid and
            w.objsubid == h.objsubid,
        where:
          w.pid == ^waiter and h.pid == ^holder and w.locktype == "advisory" and
            h.locktype == "advisory",
        where: not w.granted and h.granted and w.mode == ^requested_mode and h.mode == ^held_mode
      )
    )
  end
end
