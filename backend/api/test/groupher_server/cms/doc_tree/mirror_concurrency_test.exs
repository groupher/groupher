defmodule GroupherServer.CMS.DocTree.MirrorConcurrencyTest do
  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias CMS.Articles.MutationLock
  alias CMS.Docs.{Collections, Impact}
  alias CMS.DocTree.Commands.{BeginEdit, DeleteWorkspaceNode, Enqueue, ReleaseQueue, SaveQueue}
  alias CMS.DocTree.Commands.PurgeWorkspaceTrash
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticleBinding,
    ArticleLifecycle,
    ArticlePublic,
    ArticleWorkingCopy,
    CommandReceipt,
    DocsQueueArticle,
    DocsRelease,
    DocsReleaseArticle,
    DocsTrashedArticle,
    DocsTrashedTreeNode,
    DocsTreeNode,
    TrashAction
  }

  alias CMS.Docs.Commands.MirrorPage
  alias CMS.DocTree.Commands.CreateWorkspaceNode

  test "两个集合双向共享公开正文，首个位置撤下保留正文，最后位置撤下才下线" do
    f = mirror_fixture()

    for {site, peer, title} <- [{f.x, f.y, "Desktop V2"}, {f.y, f.x, "Cloud V3"}] do
      before = Repo.get!(ArticlePublic, f.id)
      {:ok, peer_queue} = Queue.read(peer)
      enqueue_title(site, f.owner, open_default(f, site), title)
      assert {:ok, _} = release(site, f.owner)

      current = Repo.get!(ArticlePublic, f.id)
      refute current.snapshot_id == before.snapshot_id
      assert current.title == title
      assert {:ok, ^peer_queue} = Queue.read(peer)
      assert_visible(site, f.id, title)
      assert_visible(peer, f.id, title)
    end

    public = Repo.get!(ArticlePublic, f.id)
    queue_removal(f.x, f)
    assert {:ok, _} = release(f.x, f.owner)
    assert_withdrawn(f.x)
    assert_visible(f.y, f.id, public.title)
    assert Repo.get!(ArticlePublic, f.id).snapshot_id == public.snapshot_id
    assert Repo.get_by!(ArticleLifecycle, article_id: f.id).state == :published

    queue_removal(f.y, f)
    assert {:ok, _} = release(f.y, f.owner)
    assert_last_position_removed(f)
  end

  @tag sandbox_isolation: "REPEATABLE READ"
  test "撤下一个位置不冻结另一集合的编辑，恢复原位置不改变共享公开头" do
    f = mirror_fixture()
    before = Repo.get!(ArticlePublic, f.id)
    {:ok, result} = queue_removal(f.x, f)
    assert {:ok, _} = release(f.x, f.owner)
    work = open_default(f, f.y)
    assert work.article_id == f.id
    {:ok, queue} = Queue.read(f.x)
    {:ok, item} = CMS.Articles.CommunityTrashQuery.get(f.x, f.owner, :doc, result.trash_action_id)

    assert {:ok, _} =
             CMS.DocTree.Commands.RestoreWorkspaceNode.execute(
               f.x,
               queue.tree_lock_version,
               queue.queue_revision,
               result.trash_action_id,
               item.record_revision,
               :restore_original,
               nil,
               f.owner,
               Ecto.UUID.generate()
             )

    assert Repo.get!(ArticlePublic, f.id) == before
    assert Repo.get!(ArticleWorkingCopy, work.id) == work
    assert_visible(f.y, f.id, before.title)

    refute Repo.get_by(DocsTrashedArticle,
             collection_id: f.x.docs_collection_id,
             article_id: f.id
           )
  end

  test "两个集合均已撤下时，清理一份回收记录保留另一份及共享默认副本和绑定" do
    f = mirror_fixture()

    for site <- [f.x, f.y] do
      queue_removal(site, f)
      assert {:ok, _} = release(site, f.owner)
    end

    assert_last_position_removed(f)

    first =
      Repo.get_by!(DocsTrashedArticle, collection_id: f.x.docs_collection_id, article_id: f.id)

    other =
      Repo.get_by!(DocsTrashedArticle, collection_id: f.y.docs_collection_id, article_id: f.id)

    action = Repo.get!(TrashAction, first.trash_action_id)
    other_action = Repo.get!(TrashAction, other.trash_action_id)
    other_node = Repo.get_by!(DocsTrashedTreeNode, trash_action_id: other_action.id, doc_id: f.id)
    default = Repo.get_by!(ArticleWorkingCopy, article_id: f.id, scope_type: :default)
    binding = Repo.get_by!(ArticleBinding, community_id: f.x.id, article_id: f.id)
    {:ok, queue} = Queue.read(f.x)

    assert {:ok, %{done: true}} =
             PurgeWorkspaceTrash.execute(
               f.x,
               queue.queue_revision,
               action.hash_id,
               f.owner,
               Ecto.UUID.generate()
             )

    refute Repo.get(TrashAction, action.id)
    refute Repo.get(DocsTrashedArticle, first.id)
    refute Repo.get_by(DocsTrashedTreeNode, trash_action_id: action.id)
    assert Repo.get!(TrashAction, other_action.id) == other_action
    assert Repo.get!(DocsTrashedArticle, other.id) == other
    assert Repo.get!(DocsTrashedTreeNode, other_node.id) == other_node
    assert Repo.get!(ArticleWorkingCopy, default.id) == default
    assert Repo.get!(ArticleBinding, binding.id) == binding
    assert_last_position_removed(f)
  end

  @tag timeout: 60_000
  test "两条连接竞争发布同一公开版本，后到的候选不能覆盖先提交的正文" do
    with_committed_fixture(fn f ->
      default = open_default(f, f.x)
      enqueue_title(f.x, f.owner, default, "Desktop V2")
      enqueue_title(f.y, f.owner, default, "Cloud V2")
      first = prepare_release(f.x, f.owner)
      second = prepare_release(f.y, f.owner)

      assert is_binary(first.token)
      assert is_binary(second.token)

      assert [{:ok, published}, {:error, :docs_impact_confirmation_required}] =
               compete(f.id, first, second)

      assert_sealed(published, f.x)
      assert_visible(f.x, f.id, "Desktop V2")
      assert_visible(f.y, f.id, "Desktop V2")
      assert {:ok, queue} = Queue.read(f.y)
      assert queue.queue_revision == second.revision
      refute Repo.get_by(CommandReceipt, command_id: second.command_id)
      member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: f.id)
      assert Repo.get!(ArticleWorkingCopy, member.working_copy_id).title == "Cloud V2"

      # 重新确认影响范围后仍须拒绝陈旧候选，区分范围变化和公开版本冲突。
      refreshed = prepare_release(f.y, f.owner)
      refute refreshed.token == second.token
      assert {:error, :public_conflict} = execute(refreshed)
      assert_visible(f.x, f.id, "Desktop V2")
      assert_visible(f.y, f.id, "Desktop V2")
    end)
  end

  @tag timeout: 60_000
  test "两条连接同时撤下共享页面，最后一次提交清除公开头并保留恢复副本" do
    with_committed_fixture(fn f ->
      queue_removal(f.x, f)
      queue_removal(f.y, f)
      first = prepare_release(f.y, f.owner)
      second = prepare_release(f.x, f.owner)
      assert [{:ok, removed}, {:ok, last}] = compete(f.id, first, second)
      assert_sealed(removed, f.y)
      assert_sealed(last, f.x)
      assert_last_position_removed(f)

      for release <- [removed, last] do
        assert %{action: :delete, snapshot_id: nil} =
                 Repo.get_by!(DocsReleaseArticle,
                   release_id: release.release_id,
                   article_id: f.id
                 )
      end
    end)
  end

  @tag timeout: 60_000
  test "新增镜像的发布先拿到锁时，原位置并发撤下保留共享头" do
    with_committed_fixture(:pending, fn f ->
      public = Repo.get!(ArticlePublic, f.id)
      queue_removal(f.x, f)
      first = prepare_release(f.y, f.owner)
      second = prepare_release(f.x, f.owner)
      assert is_binary(first.token)
      assert [{:ok, added}, {:ok, removed}] = compete(f.id, first, second)
      assert_sealed(added, f.y)
      assert_sealed(removed, f.x)
      assert_withdrawn(f.x)
      assert_visible(f.y, f.id, public.title)
      assert Repo.get!(ArticlePublic, f.id) == public
    end)
  end

  @tag timeout: 60_000
  test "原位置先撤下时，迟到的新增镜像不能复活已下线正文" do
    with_committed_fixture(:pending, fn f ->
      queue_removal(f.x, f)
      first = prepare_release(f.x, f.owner)
      second = prepare_release(f.y, f.owner)
      assert is_binary(second.token)
      assert {:ok, before} = Queue.read(f.y)

      assert [{:ok, removed}, {:error, :docs_impact_confirmation_required}] =
               compete(f.id, first, second)

      assert_sealed(removed, f.x)
      assert {:ok, ^before} = Queue.read(f.y)
      refute Repo.get_by(CommandReceipt, command_id: second.command_id)
      assert_last_position_removed(f)
    end)
  end

  defp mirror_fixture(stage \\ :published) do
    slug = "mirror-" <> Base.encode16(:crypto.strong_rand_bytes(9), case: :lower)
    {:ok, owner} = db_insert(:user, %{login: slug})
    {:ok, community} = mock_community(owner, %{slug: slug, aka: slug, title: slug})
    {:ok, x} = Collections.ensure_default(community)
    {:ok, y} = Collections.create(community, %{slug: "cloud", title: "Cloud"})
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

    if stage == :published do
      request = prepare_release(y, owner)
      assert is_binary(request.token)
      assert {:ok, mirrored} = execute(request)
      assert_sealed(mirrored, y)
      assert_visible(y, doc.id, public.title)
    end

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

  defp open_default(f, site) do
    public = Repo.get!(ArticlePublic, f.id)

    assert {:ok, opened} =
             BeginEdit.execute(site, f.id, public.snapshot_id, f.owner, Ecto.UUID.generate())

    Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
  end

  defp enqueue_title(site, owner, default, title) do
    {:ok, queue} = Queue.read(site)
    entries = [%{article_id: default.article_id, default_revision: default.revision}]

    assert {:ok, _} =
             Enqueue.execute(site, queue.queue_revision, entries, owner, Ecto.UUID.generate())

    {:ok, queued} = Queue.read(site)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queued.id, article_id: default.article_id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, _} =
             SaveQueue.execute(
               site,
               queued.queue_revision,
               default.article_id,
               copy.revision,
               %{title: title},
               owner,
               Ecto.UUID.generate()
             )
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

  # 两条真实连接需要已提交的夹具。仅通过本轮社区的销毁流程回收历史。
  defp with_committed_fixture(stage \\ :published, fun) do
    Sandbox.unboxed_run(Repo, fn ->
      f = mirror_fixture(stage)

      try do
        fun.(f)
      after
        lifecycle = CMS.Communities.Lifecycle

        assert {:ok, _} =
                 lifecycle.request_destroy(f.x.id,
                   recover_until: DateTime.add(DateTime.utc_now(:second), -1, :second),
                   operation_ref: Ecto.UUID.generate()
                 )

        assert {:ok, _} = lifecycle.schedule_destroy(f.x.id, operation_ref: Ecto.UUID.generate())
        assert {:ok, _} = lifecycle.destroy(f.x.id, operation_ref: Ecto.UUID.generate())
      end
    end)
  end

  defp compete(article_id, first, second) do
    parent = self()
    ref = make_ref()
    tasks = for request <- [first, second], do: release_task(parent, ref, article_id, request)
    [leader, follower] = tasks
    handler = {__MODULE__, ref}
    event = Repo.config() |> Keyword.fetch!(:telemetry_prefix) |> Kernel.++([:query])
    key = MutationLock.key(first.site, :doc, article_id)
    <<lock_key::signed-64, _::binary>> = :crypto.hash(:sha256, key)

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
          {parent, ref, leader.pid, lock_key}
        )

      send(leader.pid, {ref, :start})
      assert_receive {^ref, :locked}, 10_000
      assert_article_lock(databases[leader.pid], lock_key)
      send(follower.pid, {ref, :start})

      await_community_waiter(
        databases[leader.pid],
        databases[follower.pid],
        System.monotonic_time(:millisecond) + 2_000
      )

      :telemetry.detach(handler)
      send(leader.pid, {ref, :continue})
      Enum.map(tasks, &Task.await(&1, 20_000))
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
        %{query: query, params: [keys], result: {:ok, _}},
        {parent, ref, pid, key}
      ) do
    # 标量锁传一个整数，批量锁传一个 bigint[]。只在目标文章的独占锁成功后暂停。
    if self() == pid and String.contains?(query, "pg_advisory_xact_lock(") and
         key in List.wrap(keys) do
      send(parent, {ref, :locked})

      receive do
        {^ref, :continue} -> :ok
      after
        3_000 -> :ok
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

  # 同社区的两个发布先在 Gate 竞争社区行，后到者还未进入文章锁阶段。
  defp await_community_waiter(holder, waiter, deadline) do
    waiting =
      Repo.exists?(
        from(activity in "pg_stat_activity",
          prefix: "pg_catalog",
          where: activity.pid == ^waiter and activity.wait_event_type == "Lock",
          where: fragment("? = ANY(pg_blocking_pids(?))", ^holder, activity.pid),
          where: like(activity.query, "%communities%") and like(activity.query, "%FOR UPDATE%")
        )
      )

    unless waiting do
      assert System.monotonic_time(:millisecond) < deadline,
             "第二条连接没有在社区行锁上等待首个发布事务"

      Process.sleep(10)
      await_community_waiter(holder, waiter, deadline)
    end
  end
end
