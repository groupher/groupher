defmodule GroupherServer.Test.CMS.Articles.BindingInstancesTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import GroupherServer.Support.Factory

  alias Ecto.Adapters.SQL.Sandbox
  alias GroupherServer.{CMS, Repo}
  alias CMS.Articles.{BindingInstances, BindingPersist, BindingTrashPersist}
  alias CMS.Model.{Article, ArticleBinding, BindingInstance}

  setup context do
    unless context[:committed] do
      :ok = Sandbox.checkout(Repo)
    end

    :ok
  end

  test "原操作在同一物理行回迁后不能复活已关闭实例" do
    in_transaction(fn ->
      {x, post, _, actor} = mock_article(:post)
      {:ok, y} = mock_community(actor)
      article = Repo.get!(Article, post.id)
      binding = physical(article, x)
      operation = Ecto.UUID.generate()

      assert {:error, :binding_instance_unverified} =
               BindingInstances.resolve_active_scopes_in_transaction([binding])

      assert {:ok, first} = BindingInstances.open_in_transaction(binding, operation)
      assert {:ok, ^first} = BindingInstances.open_in_transaction(binding, operation)

      assert {:error, :binding_instance_conflict} =
               BindingInstances.open_in_transaction(binding, Ecto.UUID.generate())

      assert {:ok, middle} = move(article, x, y, first, Ecto.UUID.generate())

      assert {:error, :binding_scope_mismatch} =
               BindingInstances.resolve_active_scopes_in_transaction([binding])

      assert {:ok, last} = move(article, y, x, middle, Ecto.UUID.generate())
      assert first.id < middle.id and middle.id < last.id
      assert first.physical_binding_id == middle.physical_binding_id
      assert last.physical_binding_id == binding.id

      assert {:error, :binding_instance_closed} =
               BindingInstances.open_in_transaction(physical(article, x), operation)

      assert {:ok, closed} = BindingInstances.history(first.id)
      assert closed.close_reason == :move
      assert {:ok, %{scope_type: :binding, scope_ref: id}} = BindingInstances.scope(closed)
      assert id == first.id
      assert closed.community_ref == x.ref

      assert {:ok, {:replayed, [^closed]}} =
               BindingInstances.close_in_transaction(
                 [first],
                 closed.close_operation_ref,
                 :move
               )

      assert {:error, :binding_instance_closed} =
               BindingInstances.close_in_transaction(
                 [first],
                 Ecto.UUID.generate(),
                 :move
               )

      assert {:error, :binding_instance_conflict} =
               BindingInstances.close_in_transaction([last], closed.close_operation_ref, :move)

      assert {:ok, [^last]} =
               BindingInstances.resolve_active_scopes_in_transaction([
                 physical(article, x)
               ])

      assert Repo.aggregate(
               from(i in BindingInstance, where: i.article_id == ^article.id),
               :count
             ) ==
               3

      {:ok, :verified}
    end)
  end

  test "镜像重复写、隐藏恢复和目标合并保留目标实例" do
    in_transaction(fn ->
      {x, post, _, actor} = mock_article(:post)
      {:ok, y} = mock_community(actor)
      article = Repo.get!(Article, post.id)

      {:ok, source} =
        BindingInstances.open_in_transaction(physical(article, x), Ecto.UUID.generate())

      {:ok, target} = BindingPersist.mirror(article, y)

      {:ok, destination} =
        BindingInstances.open_in_transaction(target, Ecto.UUID.generate())

      {:ok, repeated} = BindingPersist.mirror(article, y)

      assert {:ok, [^destination, ^source, ^destination]} =
               BindingInstances.resolve_active_scopes_in_transaction([
                 repeated,
                 physical(article, x),
                 target
               ])

      assert {:ok, %{row: trash}} = BindingTrashPersist.hide(article, y, actor)

      assert {:ok, [^destination]} =
               BindingInstances.resolve_active_scopes_in_transaction([target])

      assert {:ok, _} = BindingTrashPersist.restore(article, y, trash.id, "1")

      operation = Ecto.UUID.generate()
      assert {:ok, ^destination} = move(article, x, y, source, operation)
      assert {:ok, %{close_reason: :merge}} = BindingInstances.history(source.id)
      refute Repo.get(ArticleBinding, source.physical_binding_id)
      {:ok, rebuilt} = BindingPersist.mirror(article, x)
      {:ok, fresh} = BindingInstances.open_in_transaction(rebuilt, Ecto.UUID.generate())
      refute rebuilt.id == source.physical_binding_id
      assert {:ok, :replayed} = move(article, x, y, source, operation)
      assert {:error, :binding_instance_conflict} =
               BindingInstances.close_in_transaction([fresh], operation, :merge)
      assert Repo.get(ArticleBinding, rebuilt.id)

      assert {:error, :mixed_binding_closure} =
               BindingInstances.close_in_transaction([source, fresh], operation, :merge)

      assert {:error, :binding_instance_closed} =
               BindingInstances.close_in_transaction([source], operation, :move)

      assert {:ok, [^fresh, ^destination]} =
               BindingInstances.resolve_active_scopes_in_transaction([rebuilt, target])

      assert {:ok, [^destination]} =
               BindingInstances.resolve_active_scopes_in_transaction([target])

      {:ok, :verified}
    end)
  end

  test "解绑重建保留旧证据且同一范围的旧操作不能换物理行" do
    in_transaction(fn ->
      {_, post, _, actor} = mock_article(:post)
      {:ok, y} = mock_community(actor)
      article = Repo.get!(Article, post.id)
      {:ok, target} = BindingPersist.mirror(article, y)
      operation = Ecto.UUID.generate()
      {:ok, original} = BindingInstances.open_in_transaction(target, operation)

      assert {:ok, :done} =
               Repo.transact(fn ->
                 with {:ok, {:closed, [_]}} <-
                        BindingInstances.close_in_transaction(
                          [original],
                          Ecto.UUID.generate(),
                          :unbind
                        ) do
                   BindingPersist.unmirror(article, y)
                 end
               end)

      {:ok, rebuilt} = BindingPersist.mirror(article, y)
      refute target.id == rebuilt.id

      assert {:error, :binding_instance_conflict} =
               BindingInstances.open_in_transaction(rebuilt, operation)

      assert {:ok, fresh} =
               BindingInstances.open_in_transaction(rebuilt, Ecto.UUID.generate())

      refute fresh.id == original.id
      assert {:ok, %{close_reason: :unbind}} = BindingInstances.history(original.id)
      {:ok, :verified}
    end)
  end

  test "批量终止及删除失败一起回滚，成功后只保留原终局" do
    {:ok, {article, x, y, source, destination, target}} =
      Repo.transact(fn ->
        {x, post, _, actor} = mock_article(:post)
        {:ok, y} = mock_community(actor)
        article = Repo.get!(Article, post.id)
        {:ok, target} = BindingPersist.mirror(article, y)

        {:ok, source} =
          BindingInstances.open_in_transaction(physical(article, x), Ecto.UUID.generate())

        {:ok, destination} =
          BindingInstances.open_in_transaction(target, Ecto.UUID.generate())

        {:ok, {article, x, y, source, destination, target}}
      end)

    operation = Ecto.UUID.generate()

    in_transaction(fn ->
      assert {:error, :binding_instance_conflict} =
               BindingInstances.close_in_transaction(
                 [source, %{destination | community_ref: "wrong"}],
                 operation,
                 :purge
               )

      {:ok, :verified}
    end)

    assert {:error, :interrupted} =
             Repo.transact(fn ->
               assert {:ok, {:closed, [_, _]}} =
                        BindingInstances.close_in_transaction(
                          [destination, source],
                          operation,
                          :purge
                        )

               assert {:ok, :done} = BindingPersist.unmirror(article, y)
               {:error, :interrupted}
             end)

    in_transaction(fn ->
      assert {:ok, [^source, ^destination]} =
               BindingInstances.resolve_active_scopes_in_transaction([
                 physical(article, x),
                 target
               ])

      assert {:ok, :done} =
               Repo.transact(fn ->
                 with {:ok, {:closed, [_]}} <-
                        BindingInstances.close_in_transaction(
                          [destination],
                          operation,
                          :purge
                        ) do
                   BindingPersist.unmirror(article, y)
                 end
               end)

      assert {:ok, %{close_reason: :purge}} = BindingInstances.history(destination.id)

      assert {:error, :mixed_binding_closure} =
               BindingInstances.close_in_transaction([source, destination], operation, :purge)

      assert {:error, :invalid_binding_closure} =
               BindingInstances.close_in_transaction([], operation, :purge)

      assert {:ok, ^source} = BindingInstances.history(source.id)

      assert {:ok, [^source]} =
               BindingInstances.resolve_active_scopes_in_transaction([physical(article, x)])

      {:ok, :verified}
    end)
  end

  test "社区清理批量关闭原实例，保留另一社区的活动范围" do
    in_transaction(fn ->
      {x, post, _, actor} = mock_article(:post)
      {:ok, y} = mock_community(actor)
      article = Repo.get!(Article, post.id)
      {:ok, mirror} = BindingPersist.mirror(article, y)
      {:ok, retained} = BindingInstances.open_in_transaction(mirror, Ecto.UUID.generate())

      {:ok, original} =
        BindingInstances.open_in_transaction(physical(article, x), Ecto.UUID.generate())

      {_, second, _, _} = mock_article(:post, x, actor)

      {:ok, other} =
        BindingInstances.open_in_transaction(physical(second, x), Ecto.UUID.generate())

      lifecycle = Repo.get_by!(CMS.Model.CommunityLifecycle, community_id: x.id)

      {:ok, lifecycle} =
        lifecycle |> CMS.Model.CommunityLifecycle.changeset(%{state: :destroy}) |> Repo.update()

      assert {:ok, {:closed, [closed, closed_other]}} =
               BindingInstances.close_in_transaction(
                 [original, other],
                 Ecto.UUID.generate(),
                 :purge
               )

      assert {:ok, :purged} = CMS.Articles.RetainedHistory.purge_community(lifecycle)
      refute Repo.get(ArticleBinding, original.physical_binding_id)
      refute Repo.get(ArticleBinding, other.physical_binding_id)
      assert {:ok, ^closed} = BindingInstances.history(original.id)
      assert {:ok, ^closed_other} = BindingInstances.history(other.id)

      assert {:ok, {:replayed, [^closed_other, ^closed]}} =
               BindingInstances.close_in_transaction(
                 [other, original],
                 closed.close_operation_ref,
                 :purge
               )

      assert {:ok, [^retained]} = BindingInstances.resolve_active_scopes_in_transaction([mirror])
      {:ok, :verified}
    end)
  end

  test "无业务事务时拒绝写入或补建范围" do
    {x, post, _, _} = mock_article(:post)
    binding = physical(post, x)

    assert {:error, :transaction_required} =
             BindingInstances.open_in_transaction(binding, Ecto.UUID.generate())

    assert {:error, :transaction_required} =
             BindingInstances.resolve_active_scopes_in_transaction([binding])
  end

  @tag :committed
  @tag skip: System.get_env("TEST_REF_ISOLATED") != "1"
  test "两个独立连接同操作认领只产生一个实例" do
    {site, binding} =
      Sandbox.unboxed_run(Repo, fn ->
        login = "binding_" <> String.slice(Ecto.UUID.generate(), 0, 12)
        {:ok, user} = db_insert(:user, login: login)
        {:ok, site} = mock_community(user)
        {^site, post, _, _} = mock_article(:post, site, user)
        {site, physical(post, site)}
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from(i in BindingInstance, where: i.article_id == ^binding.article_id))
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
      end)
    end)

    parent = self()
    operation = Ecto.UUID.generate()

    first =
      connection(fn ->
        Repo.transact(fn ->
          assert {:ok, instance} = BindingInstances.open_in_transaction(binding, operation)
          send(parent, {:locked, backend_pid()})

          receive do
            :release -> {:ok, instance}
          after
            10_000 -> {:error, :timeout}
          end
        end)
      end)

    assert_receive {:locked, holder}, 5_000

    second =
      connection(fn ->
        Repo.transact(fn ->
          send(parent, {:waiting, backend_pid()})
          BindingInstances.open_in_transaction(binding, operation)
        end)
      end)

    assert_receive {:waiting, waiter}, 5_000
    refute holder == waiter

    try do
      assert Sandbox.unboxed_run(Repo, fn ->
               Enum.any?(1..80, fn _ ->
                 blocked =
                   Repo.exists?(
                     from(a in "pg_stat_activity",
                       where:
                         a.pid == ^waiter and
                           fragment("? = ANY(pg_blocking_pids(?))", ^holder, a.pid)
                     )
                   )

                 if not blocked, do: Process.sleep(15)
                 blocked
               end)
             end)
    after
      send(first.pid, :release)
    end

    assert {:ok, instance} = Task.await(first)
    assert {:ok, ^instance} = Task.await(second)

    assert Sandbox.unboxed_run(Repo, fn ->
             Repo.aggregate(
               from(i in BindingInstance, where: i.article_id == ^binding.article_id),
               :count
             )
           end) == 1
  end

  defp in_transaction(fun) do
    assert {:ok, :verified} = Repo.transact(fun)
  end

  defp move(article, from_site, to_site, source, operation) do
    Repo.transact(fn ->
      target = Repo.get_by(ArticleBinding, article_id: article.id, community_id: to_site.id)
      reason = if target, do: :merge, else: :move

      with {:ok, {:closed, [_]}} <-
             BindingInstances.close_in_transaction([source], operation, reason),
           {:ok, _} <- BindingPersist.move(article, from_site, to_site) do
        result = physical(article, to_site)

        if target do
          with {:ok, [instance]} <-
                 BindingInstances.resolve_active_scopes_in_transaction([result]) do
            {:ok, instance}
          end
        else
          BindingInstances.open_in_transaction(result, operation)
        end
      else
        {:ok, {:replayed, [_]}} -> {:ok, :replayed}
        {:error, _} = error -> error
      end
    end)
  end

  defp physical(article, site) do
    Repo.get_by!(ArticleBinding, article_id: article.id, community_id: site.id)
  end

  defp connection(fun) do
    Task.async(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.checkout(fun) end) end)
  end

  defp backend_pid do
    Repo.one!(
      from(a in "pg_stat_activity", where: a.pid == fragment("pg_backend_pid()"), select: a.pid)
    )
  end
end
