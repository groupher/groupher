defmodule GroupherServer.CMS.DocTree.GateDocsBatchTest do
  use GroupherServer.TestMate, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Test.DocsPublicReadFixture
  alias CMS.Articles.MutationLock
  alias CMS.DocTree.Commands.{BeginEdit, CreateWorkspaceNode, Enqueue}
  alias CMS.DocTree.Publish.{Affected, Lifecycle, Queue, SiteLock}
  alias CMS.Gate.{Access.Check, Decision}
  alias CMS.Model.{ArticleCoAuthor, ArticlePublic, ArticleReviewBlock, ArticleSnapshot}
  alias CMS.Model.{ArticleWorkingCopy, DocsQueueArticle, DocsQueueArticleContributor}
  alias Helper.ORM.AdvisoryLock

  setup context do
    if context[:committed_fixture], do: :ok, else: fixture()
  end

  defp fixture do
    {:ok, fixture} = DocsPublicReadFixture.two_sites()
    ids = Enum.sort(Enum.map(fixture.docs, & &1.id))
    %{site: fixture.x, actor: fixture.actor, ids: ids}
  end

  test "批量独占准入去重后按文章 ID 排序，查询数与单篇一致", ctx do
    [first, second] = ctx.ids

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               one =
                 count_queries(fn -> MutationLock.admit([first], [ctx.site.id], :exclusive) end)

               two =
                 count_queries(fn ->
                   MutationLock.admit([second, first, second, nil], [ctx.site.id], :exclusive)
                 end)

               assert one > 0
               assert two == one
               assert {:ok, :pass} = MutationLock.admit([], [ctx.site.id], :exclusive)
               {:ok, :pass}
             end)
  end

  @tag :committed_fixture
  test "批量独占准入按文章 ID 而非散列值持锁，等待后一个时首个仍排斥共享读" do
    Sandbox.unboxed_run(Repo, fn ->
      first = "00000000-0000-4000-8000-000000000002"
      second = "00000000-0000-4000-8000-000000000003"
      first_key = article_key(first)
      second_key = article_key(second)
      assert first_key > second_key
      parent = self()
      ref = make_ref()

      assert {:ok, waiter} =
               Repo.transaction(fn ->
                 holder = backend_pid()
                 assert {:ok, :acquired} = Helper.ORM.AdvisoryLock.acquire!(second_key)

                 waiter =
                   Task.async(fn ->
                     Sandbox.unboxed_run(Repo, fn ->
                       Repo.transact_result(fn ->
                         send(parent, {ref, backend_pid()})
                         MutationLock.admit([second, first, first], [], :exclusive)
                       end)
                     end)
                   end)

                 assert_receive {^ref, pid}, 5_000
                 await_blocked(holder, pid, System.monotonic_time(:millisecond) + 5_000)

                 assert Repo.one!(
                          from(
                            l in fragment(
                              "pg_try_advisory_xact_lock_shared(?::bigint)",
                              ^first_key
                            ),
                            select: fragment("?", l)
                          )
                        ) == false

                 waiter
               end)

      assert {:ok, :pass} = Task.await(waiter, 10_000)

      assert {:ok, :released} =
               Repo.transaction(fn ->
                 for key <- [first_key, second_key] do
                   assert Repo.one!(
                            from(l in fragment("pg_try_advisory_xact_lock(?::bigint)", ^key),
                              select: fragment("?", l)
                            )
                          ) == true
                 end

                 :released
               end)
    end)
  end

  @tag :committed_fixture
  test "共享准入去重后每批查询数固定，绑定与文章都保持共享锁" do
    with_real_site(fn site, actor ->
      {site, a, _, _} = mock_article(:doc, site, actor)
      {_, b, _, _} = mock_article(:doc, site, actor)
      [first, second] = Enum.sort([a.id, b.id])

      assert {:ok, :pass} =
               Repo.transact_result(fn ->
                 for id <- [first, second] do
                   assert held_mode(article_key(id)) == nil
                   assert held_mode(binding_key(id, site.id)) == nil
                 end

                 one = count_queries(fn -> MutationLock.admit([first], [site.id], :shared) end)

                 two =
                   count_queries(fn ->
                     MutationLock.admit([second, first, second, nil], [site.id], :shared)
                   end)

                 assert one > 0
                 assert two == one

                 for id <- [first, second] do
                   assert held_mode(article_key(id)) == "ShareLock"
                   assert held_mode(binding_key(id, site.id)) == "ShareLock"
                 end

                 {:ok, :pass}
               end)
    end)
  end

  @tag :committed_fixture
  test "共享准入按文章顺序取得全部绑定锁后才申请父锁，阻塞时不越过当前键" do
    with_real_site(fn site, _actor ->
      [first, second, third] = Enum.sort(for _ <- 1..3, do: Ecto.UUID.generate())

      assert {:ok, waiter} =
               Repo.transaction(fn ->
                 {:ok, :acquired} = AdvisoryLock.acquire!(binding_key(second, site.id))
                 {waiter, pid} = waiting_admission([third, second, first], site.id, :shared)
                 assert held_mode(binding_key(first, site.id), pid) == "ShareLock"
                 assert held_mode(binding_key(third, site.id), pid) == nil
                 assert held_mode(article_key(first), pid) == nil
                 waiter
               end)

      assert {:ok, :pass} = Task.await(waiter, 10_000)
    end)
  end

  @tag :committed_fixture
  test "父独占锁持有者可重入共享准入，竞争写方完成前仍持有绑定独占锁" do
    with_real_site(fn site, _actor ->
      [first, second] = Enum.sort([Ecto.UUID.generate(), Ecto.UUID.generate()])

      assert {:ok, writer} =
               Repo.transaction(fn ->
                 {:ok, :pass} = MutationLock.admit([first], [site.id], :exclusive)
                 {writer, pid} = waiting_admission([first], site.id, :binding_write)
                 assert held_mode(binding_key(first, site.id), pid) == "ExclusiveLock"

                 Repo.one!(
                   from(s in fragment("set_config('lock_timeout', '2s', true)"), select: 1)
                 )

                 assert {:ok, :pass} = MutationLock.admit([second, first], [site.id], :shared)
                 assert held_mode(article_key(first)) == "ExclusiveLock"
                 assert held_mode(binding_key(second, site.id)) == "ShareLock"
                 assert held_mode(article_key(second)) == "ShareLock"
                 assert held_mode(binding_key(first, site.id), pid) == "ExclusiveLock"
                 writer
               end)

      assert {:ok, :pass} = Task.await(writer, 10_000)
    end)
  end

  test "逆序入队按文章匹配冻结来源和独立副本，重放不重复写入", ctx do
    entries = enqueue_entries(ctx)
    {:ok, queue} = Queue.read(ctx.site)
    command = Ecto.UUID.generate()

    assert {:ok, result} =
             Enqueue.execute(ctx.site, queue.queue_revision, entries, ctx.actor, command)

    assert result.queue_revision == queue.queue_revision + 1

    assert {:ok, ^result} =
             Enqueue.execute(ctx.site, queue.queue_revision, entries, ctx.actor, command)

    assert {:ok, updated} = Queue.read(ctx.site)
    assert updated.queue_revision == result.queue_revision

    assert Repo.aggregate(from(m in DocsQueueArticle, where: m.queue_id == ^queue.id), :count) ==
             2

    for entry <- entries do
      id = entry.article_id
      default = Repo.get_by!(ArticleWorkingCopy, article_id: id, scope_type: :default)
      member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: id)
      source = Repo.get!(ArticleSnapshot, member.source_snapshot_id)
      copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
      assert source.source_working_copy_id == default.id
      assert source.source_revision == entry.default_revision
      assert source.article_id == id and copy.article_id == id
      assert copy.scope_type == :workspace and copy.scope_id == queue.id and copy.revision == 1
      assert length(Enum.uniq([source.body_id, copy.body_id, default.body_id])) == 3
      assert CMS.Articles.Body.document(source) == CMS.Articles.Body.document(default)
      assert CMS.Articles.Body.document(copy) == CMS.Articles.Body.document(source)

      assert [%{user_id: actor}] =
               Repo.all_by(DocsQueueArticleContributor, queue_id: queue.id, article_id: id)

      assert actor == ctx.actor.id
    end
  end

  test "后一篇默认版本失效时整批回滚，前一篇不产生快照、队列副本或成员", ctx do
    [second, first] = enqueue_entries(ctx)
    {:ok, queue} = Queue.read(ctx.site)
    stale = %{second | default_revision: second.default_revision + 1}
    before = enqueue_state(ctx.ids, queue.id)

    assert {:error, _} =
             Enqueue.execute(
               ctx.site,
               queue.queue_revision,
               [stale, first],
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, ^queue} = Queue.read(ctx.site)
    assert enqueue_state(ctx.ids, queue.id) == before

    assert {:ok, _} =
             Enqueue.execute(
               ctx.site,
               queue.queue_revision,
               [second, first],
               ctx.actor,
               Ecto.UUID.generate()
             )
  end

  @tag :committed_fixture
  test "发布授权持有社区共享锁，切换只读须等待且后续发布拒绝" do
    Sandbox.unboxed_run(Repo, fn ->
      {site, first, _, actor} = mock_article(:doc)
      {_, second, _, _} = mock_article(:doc, site, actor)
      ctx = %{site: site, actor: actor, ids: Enum.sort([first.id, second.id])}

      try do
        assert {:ok, waiter} =
                 Repo.transact_result(fn ->
                   {:ok, :pass} = authorize(ctx)
                   holder = backend_pid()
                   parent = self()
                   ref = make_ref()

                   waiter =
                     Task.async(fn ->
                       Sandbox.unboxed_run(Repo, fn ->
                         Repo.checkout(fn ->
                           send(parent, {ref, backend_pid()})

                           CMS.Communities.Lifecycle.transition(ctx.site.id, :read_only,
                             audit_action: "community.lifecycle_reconciled"
                           )
                         end)
                       end)
                     end)

                   assert_receive {^ref, pid}, 5_000
                   await_blocked(holder, pid, System.monotonic_time(:millisecond) + 5_000)
                   {:ok, waiter}
                 end)

        assert {:ok, %{state: :read_only}} = Task.await(waiter, 10_000)

        assert {:error, %Decision{allowed: false}} =
                 Repo.transact_result(fn -> authorize(ctx) end)
      after
        {:ok, _} =
          CMS.Communities.Lifecycle.request_destroy(ctx.site.id,
            recover_until: DateTime.add(DateTime.utc_now(:second), -1, :second)
          )

        {:ok, _} = CMS.Communities.Lifecycle.schedule_destroy(ctx.site.id)
        {:ok, _} = CMS.Communities.Lifecycle.destroy(ctx.site.id)
      end
    end)
  end

  test "批量发布复用锁内生命周期，单篇和两篇的鉴权查询数相同", ctx do
    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               {:ok, :acquired} = SiteLock.acquire(ctx.site)
               {:ok, affected} = Affected.lock(ctx.site, ctx.ids, [])
               {:ok, states} = Lifecycle.lock(ctx.site, ctx.ids, [])
               [first, second] = ctx.ids

               for id <- ctx.ids do
                 assert {:ok, :pass} = scalar(ctx.actor, :publish, ctx.site, id)
               end

               one =
                 count_queries(fn ->
                   Lifecycle.authorize_publish(
                     ctx.site,
                     ctx.actor,
                     %{affected | article_ids: [first]},
                     Map.take(states, [first])
                   )
                 end)

               two =
                 count_queries(fn ->
                   Lifecycle.authorize_publish(ctx.site, ctx.actor, affected, states)
                 end)

               assert one > 0
               assert two == one

               assert {:error, %Decision{allowed: false}} =
                        Lifecycle.authorize_publish(
                          ctx.site,
                          ctx.actor,
                          affected,
                          Map.put(states, second, states[first])
                        )

               {:ok, :pass}
             end)
  end

  test "批量发布只推进选版草稿，已公开文章不重复推进，错误版本拒绝", ctx do
    [first, second] = ctx.ids

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               {:ok, :acquired} = SiteLock.acquire(ctx.site)
               {:ok, _} = Affected.lock(ctx.site, ctx.ids, [])
               {:ok, states} = Lifecycle.lock(ctx.site, ctx.ids, [])
               now = DateTime.utc_now(:second)
               assert {:ok, ^states} = Lifecycle.batch_publish(states, ctx.ids, now)
               assert {:ok, %{}} = Lifecycle.batch_publish(states, [], now)

               assert {:error, :doc_lifecycle_public_mismatch} =
                        Lifecycle.batch_publish(
                          Map.put(states, first, states[second]),
                          ctx.ids,
                          now
                        )

               {:ok, :pass}
             end)
  end

  test "首次发布只推进草稿一次，旧版本不能重复写入", ctx do
    tab = create(ctx, %{type: :tab, title: "Batch"})
    group = create(ctx, %{type: :group, title: "Guide", parent_node_id: tab.node_id})
    page = create(ctx, %{type: :page, title: "New", parent_node_id: group.node_id})
    draft = page.article_id
    [published | _] = ctx.ids
    ids = Enum.sort([draft, published])

    assert {:error, :checked} =
             Repo.transaction(fn ->
               {:ok, :acquired} = SiteLock.acquire(ctx.site)
               {:ok, _} = Affected.lock(ctx.site, ids, [])
               {:ok, states} = Lifecycle.lock(ctx.site, ids, [])
               now = DateTime.utc_now(:second)
               assert states[draft].state == :draft
               assert {:ok, result} = Lifecycle.batch_publish(states, ids, now)
               assert result[published] == states[published]
               assert result[draft].state == :published
               assert result[draft].version == states[draft].version + 1
               assert result[draft].first_published_at

               assert {:error, :doc_lifecycle_public_mismatch} =
                        Lifecycle.batch_publish(states, ids, now)

               Repo.rollback(:checked)
             end)
  end

  test "共同作者的权限只作用于获邀文章，批量拒绝保留首个失败的策略错误", ctx do
    [first, second] = ctx.ids
    {:ok, actor} = db_insert(:user)
    {:ok, author} = CMS.Articles.Persist.ensure_author_exists(actor)

    member =
      Repo.insert!(
        ArticleCoAuthor.changeset(%ArticleCoAuthor{}, %{
          article_id: first,
          author_id: author.id,
          joined_at: DateTime.utc_now(:second),
          permissions: %{"article.read_draft" => true}
        })
      )

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               {:ok, :acquired} = SiteLock.acquire(ctx.site)
               {:ok, :pass} = MutationLock.admit(ctx.ids, [ctx.site.id], :shared)
               assert {:ok, :pass} = scalar(actor, :read_draft, ctx.site, first)
               assert {:error, expected} = scalar(actor, :read_draft, ctx.site, second)

               assert {:error, actual} =
                        Check.authorize_docs_in_transaction(actor, :read_draft, ctx.site, ctx.ids)

               assert actual.primary == expected.primary
               assert actual.context.doc.id == second
               assert actual.violations == expected.violations
               Repo.delete!(member)

               assert {:error, revoked} =
                        Check.authorize_docs_in_transaction(actor, :read_draft, ctx.site, ctx.ids)

               assert revoked.context.doc.id == first
               {:ok, :pass}
             end)
  end

  test "批量鉴权按请求社区读取审核事实，缺少绑定时拒绝整个批次", ctx do
    [first, second] = ctx.ids

    Repo.insert!(%ArticleReviewBlock{
      article_id: second,
      type: :human_review_hold,
      source: :request,
      source_ref: Ecto.UUID.generate(),
      applied_at: DateTime.utc_now(:second)
    })

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               {:ok, :acquired} = SiteLock.acquire(ctx.site)
               {:ok, :pass} = MutationLock.admit(ctx.ids, [ctx.site.id], :shared)
               {:ok, context} = CMS.Gate.Access.Load.doc_sites(ctx.actor, ctx.site, ctx.ids, nil)
               assert context[first].review_scope_keys == []
               assert context[second].review_scope_keys == ["platform"]
               assert context[second].review_restricted?
               assert context[first].public_available?
               assert context[first].community.id == ctx.site.id
               {:ok, :pass}
             end)

    {:ok, foreign} = mock_community(ctx.actor)
    {:ok, foreign} = CMS.Docs.Collections.ensure_default(foreign)

    assert {:error, %Decision{allowed: false}} =
             Repo.transact_result(fn ->
               {:ok, :acquired} = SiteLock.acquire(foreign)
               {:ok, :pass} = MutationLock.admit(ctx.ids, [foreign.id], :shared)
               Check.authorize_docs_in_transaction(ctx.actor, :edit, foreign, ctx.ids)
             end)
  end

  defp enqueue_entries(ctx) do
    for id <- Enum.reverse(ctx.ids) do
      public = Repo.get!(ArticlePublic, id)

      assert {:ok, opened} =
               BeginEdit.execute(
                 ctx.site,
                 id,
                 public.snapshot_id,
                 ctx.actor,
                 Ecto.UUID.generate()
               )

      %{article_id: id, default_revision: opened.revision}
    end
  end

  defp enqueue_state(ids, queue_id) do
    snapshots = Repo.all(from(s in ArticleSnapshot, where: s.article_id in ^ids, order_by: s.id))
    copies = Repo.all(from(w in ArticleWorkingCopy, where: w.article_id in ^ids, order_by: w.id))
    members = Repo.all_by(DocsQueueArticle, queue_id: queue_id)
    {snapshots, copies, members}
  end

  defp with_real_site(fun) do
    Sandbox.unboxed_run(Repo, fn ->
      {:ok, actor} = db_insert(:user)
      {:ok, site} = mock_community(actor)

      try do
        fun.(site, actor)
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
      end
    end)
  end

  defp waiting_admission(ids, site_id, mode) do
    parent = self()
    ref = make_ref()
    holder = backend_pid()

    task =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact_result(fn ->
            send(parent, {ref, backend_pid()})
            MutationLock.admit(ids, [site_id], mode)
          end)
        end)
      end)

    assert_receive {^ref, pid}, 5_000
    await_blocked(holder, pid, System.monotonic_time(:millisecond) + 5_000)
    {task, pid}
  end

  defp binding_key(id, site_id) do
    <<key::signed-64, _::binary>> = :crypto.hash(:sha256, "article_binding:#{id}:#{site_id}")
    key
  end

  defp held_mode(key, pid \\ backend_pid()) do
    <<class_id::32, object_id::32>> = <<key::signed-64>>

    Repo.one(
      from(l in "pg_locks",
        where: l.pid == ^pid and l.locktype == "advisory" and l.granted and l.objsubid == 1,
        where: fragment("?::bigint", l.classid) == type(^class_id, :integer),
        where: fragment("?::bigint", l.objid) == type(^object_id, :integer),
        order_by: l.mode,
        limit: 1,
        select: l.mode
      )
    )
  end

  defp authorize(ctx) do
    {:ok, :acquired} = SiteLock.acquire(ctx.site)
    {:ok, affected} = Affected.lock(ctx.site, ctx.ids, [])
    {:ok, states} = Lifecycle.lock(ctx.site, ctx.ids, [])
    Lifecycle.authorize_publish(ctx.site, ctx.actor, affected, states)
  end

  defp article_key(id) do
    <<key::signed-64, _::binary>> =
      :crypto.hash(:sha256, MutationLock.key(%Community{}, :doc, id))

    key
  end

  defp backend_pid do
    pid = Repo.one!(from(p in fragment("pg_backend_pid()"), select: fragment("?", p)))
    pid
  end

  defp await_blocked(holder, waiter, deadline) do
    blocked =
      Repo.exists?(
        from(p in fragment("pg_blocking_pids(?::integer)", ^waiter),
          where: fragment("? = ANY(?)", ^holder, p)
        )
      )

    unless blocked do
      assert System.monotonic_time(:millisecond) < deadline, "第二个事务未在预期锁上等待"
      Process.sleep(10)
      await_blocked(holder, waiter, deadline)
    end
  end

  defp create(ctx, attrs) do
    {:ok, queue} = Queue.read(ctx.site)

    {:ok, node} =
      CreateWorkspaceNode.execute(
        ctx.site,
        queue.tree_lock_version,
        attrs,
        ctx.actor,
        Ecto.UUID.generate()
      )

    node
  end

  defp scalar(actor, action, site, id) do
    article = Repo.get!(Article, id)

    Check.with_authorized_article_binding(actor, action, {site, article}, fn _ -> {:ok, :pass} end)
  end

  defp count_queries(fun) do
    ref = make_ref()
    prefix = Keyword.fetch!(Repo.config(), :telemetry_prefix)
    owner = self()

    :ok =
      :telemetry.attach(
        ref,
        prefix ++ [:query],
        fn _, _, _, _ ->
          if self() == owner, do: send(owner, ref)
        end,
        nil
      )

    try do
      assert {:ok, :pass} = fun.()
      count_messages(ref, 0)
    after
      :telemetry.detach(ref)
    end
  end

  defp count_messages(ref, count) do
    receive do
      ^ref -> count_messages(ref, count + 1)
    after
      0 -> count
    end
  end
end
