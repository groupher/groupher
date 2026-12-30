defmodule GroupherServer.CMS.DocTree.CrossCommunityRemovalDocsReleaseMatrixTest do
  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias CMS.Articles.MutationLock
  alias CMS.Docs.{Collections, Impact}
  alias CMS.Docs.Commands.MirrorPage
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, DeleteWorkspaceNode, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticleWorkingCopy,
    DocsRelease,
    DocsReleaseArticle,
    DocsTrashedArticle,
    DocsTrashedTreeNode,
    DocsTreeNode
  }

  for first <- [:x, :y] do
    @tag timeout: 60_000
    test "跨社区双连接撤下，#{first} 先提交时保留对侧公开头和两侧回收记录" do
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, owner} = db_insert(:user)
        x = create_site(owner)

        try do
          y = create_site(owner)

          try do
            f = mirror_fixture(x, y, owner)
            {leader, follower} = if unquote(first) == :x, do: {x, y}, else: {y, x}
            public = Repo.get!(ArticlePublic, f.id)

            for site <- [leader, follower] do
              queue_removal(site, f)
            end

            first = prepare_release(leader, owner)
            second = prepare_release(follower, owner)
            assert [{:ok, removed}, {:ok, last}] = compete(f.id, first, second, public)
            assert_sealed(removed, leader)
            assert_sealed(last, follower)
            assert_last_position_removed(f)

            for {site, result} <- [{leader, removed}, {follower, last}] do
              assert %{action: :delete, snapshot_id: nil} =
                       Repo.get_by!(DocsReleaseArticle,
                         release_id: result.release_id,
                         article_id: f.id
                       )

              assert Repo.get_by!(ArticleBinding, community_id: site.id, article_id: f.id)

              trash =
                Repo.get_by!(DocsTrashedArticle,
                  collection_id: site.docs_collection_id,
                  article_id: f.id
                )

              assert Repo.get_by!(DocsTrashedTreeNode,
                       trash_action_id: trash.trash_action_id,
                       doc_id: f.id
                     )
            end
          after
            destroy(y)
          end
        after
          destroy(x)
        end
      end)
    end
  end

  defp create_site(owner) do
    slug = "mirror-" <> Base.encode16(:crypto.strong_rand_bytes(9), case: :lower)
    {:ok, community} = mock_community(owner, %{slug: slug, aka: slug, title: slug})
    {:ok, site} = Collections.ensure_default(community)
    site
  end

  defp destroy(site) do
    lifecycle = CMS.Communities.Lifecycle

    assert {:ok, _} =
             lifecycle.request_destroy(site.id,
               recover_until: DateTime.add(DateTime.utc_now(:second), -1, :second),
               operation_ref: Ecto.UUID.generate()
             )

    assert {:ok, _} = lifecycle.schedule_destroy(site.id, operation_ref: Ecto.UUID.generate())
    assert {:ok, _} = lifecycle.destroy(site.id, operation_ref: Ecto.UUID.generate())
  end

  defp mirror_fixture(x, y, owner) do
    refute x.id == y.id
    {_, doc, _, _} = mock_article(:doc, x, owner)
    assert {:ok, primary} = Queue.read(x)
    assert Repo.get!(DocsRelease, primary.public_release_id).sealed
    {parent, revision} = create_parent(y, owner)

    attrs = %{
      article_id: doc.id,
      source_community: x.slug,
      source_collection_id: x.docs_collection_id,
      parent_node_id: parent
    }

    assert {:ok, _} = MirrorPage.execute(y, revision, attrs, owner, Ecto.UUID.generate())
    public = Repo.get!(ArticlePublic, doc.id)
    assert_visible(x, doc.id, public.title)

    assert {:ok, mirrored} = release(y, owner)
    assert_sealed(mirrored, y)
    assert_visible(y, doc.id, public.title)
    %{x: x, y: y, owner: owner, id: doc.id, title: public.title}
  end

  defp create_parent(community, owner) do
    {:ok, queue} = Queue.read(community)

    {:ok, tab} =
      CreateWorkspaceNode.execute(
        community,
        queue.tree_lock_version,
        %{type: :tab, title: "Docs"},
        owner,
        Ecto.UUID.generate()
      )

    {:ok, group} =
      CreateWorkspaceNode.execute(
        community,
        tab.tree_revision,
        %{type: :group, title: "Guide", parent_node_id: tab.node_id},
        owner,
        Ecto.UUID.generate()
      )

    {group.node_id, group.tree_revision}
  end

  defp queue_removal(site, f) do
    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :draft,
        doc_id: f.id
      )

    {:ok, queue} = Queue.read(site)

    assert {:ok, _} =
             DeleteWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               queue.queue_revision,
               node.node_id,
               nil,
               f.owner,
               Ecto.UUID.generate()
             )
  end

  defp prepare_release(site, actor) do
    assert {:ok, queue} = Queue.read(site)
    assert {:ok, %{token: token}} = Impact.preview(site, actor)

    %{
      site: site,
      actor: actor,
      revision: queue.queue_revision,
      command_id: Ecto.UUID.generate(),
      token: token
    }
  end

  defp release(site, actor), do: execute(prepare_release(site, actor))

  defp execute(request) do
    ReleaseQueue.execute(
      request.site,
      request.revision,
      request.actor,
      request.command_id,
      request.token
    )
  end

  defp assert_sealed(result, site) do
    release = Repo.get!(DocsRelease, result.release_id)
    assert release.sealed
    assert release.collection_id == site.docs_collection_id
    assert {:ok, queue} = Queue.read(site)
    assert queue.public_release_id == release.id
  end

  defp assert_visible(site, id, title) do
    assert {:ok, %{tabs: [%{groups: [%{pages: [page]}]}]}} = CMS.public_doc_tree(site)

    node =
      Repo.get_by!(DocsTreeNode,
        collection_id: site.docs_collection_id,
        stage: :public,
        doc_id: id
      )

    assert page.id == node.node_id
    binding = Repo.get_by!(ArticleBinding, community_id: site.id, article_id: id)
    path = %{community: site.slug, thread: :doc, inner_id: binding.inner_id}
    assert {:ok, %{id: ^id} = detail} = CMS.FrontDesk.article(path)
    assert {:ok, %{title: ^title}} = GroupherServer.FrontDesk.project(detail, [:title])
  end

  defp assert_withdrawn(site) do
    assert {:ok, %{tabs: tabs}} = CMS.public_doc_tree(site)
    assert Enum.all?(tabs, &(&1.groups == []))

    refute Repo.get_by(DocsTreeNode,
             collection_id: site.docs_collection_id,
             stage: :public,
             type: :page
           )
  end

  defp assert_last_position_removed(f) do
    assert_withdrawn(f.x)
    assert_withdrawn(f.y)
    refute Repo.get(ArticlePublic, f.id)
    assert Repo.get_by!(ArticleLifecycle, article_id: f.id).state == :deleted
    assert Repo.get_by!(ArticleWorkingCopy, article_id: f.id, scope_type: :default)
    binding = Repo.get_by!(ArticleBinding, community_id: f.x.id, article_id: f.id)
    path = %{community: f.x.slug, thread: :doc, inner_id: binding.inner_id}
    assert {:error, %ErrorCat.Error{reason: :article_not_found}} = CMS.FrontDesk.article(path)
  end

  defp compete(article_id, first, second, public) do
    parent = self()
    ref = make_ref()
    tasks = for request <- [first, second], do: release_task(parent, ref, article_id, request)
    [leader, follower] = tasks
    handler = {__MODULE__, ref}
    event = Repo.config() |> Keyword.fetch!(:telemetry_prefix) |> Kernel.++([:query])
    key = MutationLock.key(first.site, :doc, article_id)
    assert key == MutationLock.key(second.site, :doc, article_id)
    lock_key = lock_key(key)

    try do
      assert_receive {^ref, :ready, first_pid, first_db}, 10_000
      assert_receive {^ref, :ready, second_pid, second_db}, 10_000
      databases = %{first_pid => first_db, second_pid => second_db}
      refute first_db == second_db

      :ok =
        :telemetry.attach(
          handler,
          event,
          &__MODULE__.pause_after_lock/4,
          {parent, ref, [leader.pid, follower.pid], lock_key}
        )

      send(leader.pid, {ref, :start})
      assert_receive {^ref, :locked, pid}, 10_000
      assert pid == leader.pid
      assert_article_lock(databases[leader.pid], lock_key)
      send(follower.pid, {ref, :start})

      assert_article_lock(databases[leader.pid], site_key(first.site))

      await_article_waiter(
        databases[leader.pid],
        databases[follower.pid],
        lock_key,
        System.monotonic_time(:millisecond) + 2_000
      )

      assert_article_lock(databases[follower.pid], site_key(second.site))
      send(leader.pid, {ref, :continue})
      assert_receive {^ref, :locked, next_pid}, 10_000
      assert next_pid == follower.pid
      assert_article_lock(databases[follower.pid], lock_key)
      first_result = Task.await(leader, 20_000)
      assert_withdrawn(first.site)
      assert_visible(second.site, article_id, public.title)
      assert Repo.get!(ArticlePublic, article_id) == public
      send(follower.pid, {ref, :continue})
      [first_result, Task.await(follower, 20_000)]
    after
      :telemetry.detach(handler)
      send(leader.pid, {ref, :continue})
      Enum.each(tasks, &Task.shutdown(&1, :brutal_kill))
    end
  end

  defp release_task(parent, ref, article_id, request) do
    Task.async(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.checkout(fn ->
          pid =
            Repo.one!(
              from(a in Article, where: a.id == ^article_id, select: fragment("pg_backend_pid()"))
            )

          send(parent, {ref, :ready, self(), pid})

          receive do
            {^ref, :start} -> execute(request)
          after
            15_000 -> raise "发布任务等待启动超时"
          end
        end)
      end)
    end)
  end

  @doc false
  def pause_after_lock(
        _event,
        _measurements,
        %{query: query, params: params, result: {:ok, _}},
        {parent, ref, pids, key}
      ) do
    # 仅在当前任务成功取得目标文章的独占锁后暂停。
    if self() in pids and String.contains?(query, "pg_advisory_xact_lock(") and
         key in params do
      send(parent, {ref, :locked, self()})

      receive do
        {^ref, :continue} -> :ok
      after
        10_000 -> :ok
      end
    end
  end

  def pause_after_lock(_, _, _, _), do: :ok

  defp assert_article_lock(holder, lock_key) do
    # PostgreSQL 将单个 bigint 锁键拆成两个无符号 OID。
    <<class_id::32, object_id::32>> = <<lock_key::signed-64>>

    locks =
      Repo.all(
        from(lock in "pg_locks",
          prefix: "pg_catalog",
          where: lock.pid == ^holder and lock.locktype == "advisory" and lock.granted,
          select: {
            lock.mode,
            lock.objsubid,
            fragment("?::bigint", lock.classid),
            fragment("?::bigint", lock.objid)
          }
        )
      )

    assert {"ExclusiveLock", 1, class_id, object_id} in locks
  end

  defp site_key(site), do: lock_key("docs_site:#{site.id}:#{site.docs_collection_id}")

  defp lock_key(key) do
    <<value::signed-64, _::binary>> = :crypto.hash(:sha256, key)
    value
  end

  defp await_article_waiter(holder, waiter, key, deadline) do
    <<class_id::32, object_id::32>> = <<key::signed-64>>

    waiting =
      Repo.exists?(
        from(l in "pg_locks",
          where: l.pid == ^waiter and l.locktype == "advisory" and l.mode == "ExclusiveLock",
          where: not l.granted and l.objsubid == 1,
          where: fragment("?::bigint", l.classid) == type(^class_id, :integer),
          where: fragment("?::bigint", l.objid) == type(^object_id, :integer),
          where: fragment("? = ANY(pg_blocking_pids(?))", ^holder, l.pid)
        )
      )

    unless waiting do
      assert System.monotonic_time(:millisecond) < deadline,
             "第二条连接未在共享文章独占锁上等待首个发布事务"

      Process.sleep(10)
      await_article_waiter(holder, waiter, key, deadline)
    end
  end
end
