defmodule GroupherServer.CMS.DocTree.PublicationAcceptanceTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias CMS.Articles.{BindingInstances, MutationLock, Numbering}
  alias CMS.DocTree.Commands.{BeginEdit, Enqueue, ReleaseQueue, SaveQueue}
  alias CMS.DocTree.Publish.{Queue, SiteLock}
  alias CMS.Gate.Access.Check
  alias CMS.Model.{Article, ArticleBinding, ArticleLifecycle, ArticlePublic, ArticleSnapshot}
  alias CMS.Model.{ArticleWorkingCopy, CommunityInnerIdCounter, DocsQueueArticle, DocsRelease}
  alias CMS.Model.{DocsReleaseArticle, DocsReleaseTreeSnapshot}

  test "同社区单篇与批量首次编号竞争，后者等待计数器并获得连续且不重复的编号" do
    Sandbox.unboxed_run(Repo, fn ->
      {site, first, _, actor} = mock_article(:doc)

      try do
        {_, second, _, _} = mock_article(:doc, site, actor)
        {_, third, _, _} = mock_article(:doc, site, actor)
        {:ok, peer} = mock_community(actor)

        try do
          bindings =
            for doc <- [first, second, third] do
              assert {:ok, binding} =
                       Repo.transact_result(fn ->
                         binding =
                           Repo.insert!(
                             ArticleBinding.changeset(%ArticleBinding{}, %{
                               article_id: doc.id,
                               community_id: peer.id
                             })
                           )

                         assert {:ok, _} =
                                  BindingInstances.open_in_transaction(
                                    binding,
                                    Ecto.UUID.generate()
                                  )

                         {:ok, binding}
                       end)

              binding
            end

          [single | batch] = bindings
          parent = self()
          ref = make_ref()

          assert {:ok, {first_number, waiter}} =
                   Repo.transact_result(fn ->
                     assert {:ok, numbered} = Numbering.assign_binding_inner_id(single)
                     holder = backend_pid()

                     waiter =
                       Task.async(fn ->
                         Sandbox.unboxed_run(Repo, fn ->
                           Repo.transact_result(fn ->
                             ids = Enum.map(batch, & &1.id)

                             rows =
                               Repo.all(
                                 from(b in ArticleBinding,
                                   where: b.id in ^ids,
                                   order_by: b.article_id,
                                   lock: "FOR UPDATE"
                                 )
                               )

                             send(parent, {ref, backend_pid()})
                             Numbering.assign_binding_inner_ids(Enum.reverse(rows))
                           end)
                         end)
                       end)

                     assert_receive {^ref, pid}, 5_000
                     wait_for_counter(holder, pid, System.monotonic_time(:millisecond) + 5_000)
                     {:ok, {numbered.inner_id, waiter}}
                   end)

          assert {:ok, assigned} = Task.await(waiter, 10_000)
          assert Enum.map(assigned, & &1.inner_id) == [first_number + 2, first_number + 1]
          assert Repo.get!(CommunityInnerIdCounter, peer.id).next_inner_id == first_number + 3
          stored = Enum.map(bindings, &Repo.get!(ArticleBinding, &1.id).inner_id)
          assert Enum.sort(stored) == Enum.to_list(first_number..(first_number + 2))
        after
          assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(peer.slug)
        end
      after
        assert {:ok, :ok} = CMS.Seeds.FullCommunity.delete(site.slug)
      end
    end)
  end

  test "空批、单篇、百篇和重复输入与单项鉴权一致，混入缺失身份时整批拒绝" do
    {site, doc, _, owner} = mock_article(:doc)
    article = Repo.get!(Article, doc.id)
    now = DateTime.utc_now(:second)

    drafts =
      for _ <- 1..99 do
        draft =
          Repo.insert!(
            Article.changeset(%Article{}, %{author_id: article.author_id, thread: :doc})
          )

        Repo.insert!(
          ArticleBinding.changeset(%ArticleBinding{}, %{
            article_id: draft.id,
            community_id: site.id
          })
        )

        Repo.insert!(
          ArticleLifecycle.changeset(%ArticleLifecycle{}, %{
            article_id: draft.id,
            thread: :doc,
            state: :draft,
            version: 1,
            changed_at: now
          })
        )

        draft
      end

    articles = [article | drafts]
    ids = Enum.map(articles, & &1.id)

    assert {:ok, :pass} =
             Repo.transact_result(fn ->
               assert {:ok, :acquired} = SiteLock.acquire(site)
               assert {:ok, :pass} = MutationLock.admit(ids, [site.id], :shared)

               for action <- [:read_draft, :edit, :publish] do
                 assert {:ok, :pass} =
                          Check.authorize_docs_in_transaction(owner, action, site, [])

                 for item <- articles do
                   assert {:ok, :pass} =
                            Check.with_authorized_article_binding(
                              owner,
                              action,
                              {site, item},
                              fn _ -> {:ok, :pass} end
                            )
                 end

                 for input <- [[doc.id], ids, Enum.reverse(ids) ++ [doc.id]] do
                   assert {:ok, :pass} =
                            Check.authorize_docs_in_transaction(owner, action, site, input)
                 end

                 assert {:error, :invalid_doc_identity} =
                          Check.authorize_docs_in_transaction(owner, action, site, [
                            Ecto.UUID.generate() | ids
                          ])
               end

               {:ok, :pass}
             end)
  end

  test "发布回滚后重试只推进一次版本，历史树与公开头按每次提交的快照对应" do
    {site, doc, _, owner} = mock_article(:doc)
    {_, peer, _, _} = mock_article(:doc, site, owner)
    original = Repo.get!(ArticlePublic, doc.id)
    unchanged = Repo.get!(ArticlePublic, peer.id)
    revision = Repo.get!(Article, doc.id).doc_publication_revision

    versions =
      for {title, offset} <- Enum.with_index(["V2", "V3"], 1) do
        head = Repo.get!(ArticlePublic, doc.id)

        assert {:ok, opened} =
                 BeginEdit.execute(site, doc.id, head.snapshot_id, owner, Ecto.UUID.generate())

        assert {:ok, queue} = Queue.read(site)
        entry = %{article_id: doc.id, default_revision: opened.revision}

        assert {:ok, _} =
                 Enqueue.execute(site, queue.queue_revision, [entry], owner, Ecto.UUID.generate())

        assert {:ok, pending} = Queue.read(site)
        member = Repo.get_by!(DocsQueueArticle, queue_id: pending.id, article_id: doc.id)
        copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

        assert {:ok, _} =
                 SaveQueue.execute(
                   site,
                   pending.queue_revision,
                   doc.id,
                   copy.revision,
                   %{title: title},
                   owner,
                   Ecto.UUID.generate()
                 )

        assert {:ok, ready} = Queue.read(site)
        command = Ecto.UUID.generate()
        publish = fn -> ReleaseQueue.execute(site, ready.queue_revision, owner, command) end

        assert {:error, :rollback} =
                 Repo.transact_result(fn ->
                   assert {:ok, _} = publish.()
                   assert Repo.get!(Article, doc.id).doc_publication_revision == revision + offset
                   {:error, :rollback}
                 end)

        assert Repo.get!(ArticlePublic, doc.id) == head
        assert Repo.get!(Article, doc.id).doc_publication_revision == revision + offset - 1
        assert {:ok, ^ready} = Queue.read(site)
        assert {:ok, result} = publish.()
        assert {:ok, ^result} = publish.()
        assert Repo.get!(Article, doc.id).doc_publication_revision == revision + offset
        public = Repo.get!(ArticlePublic, doc.id)
        refute public.snapshot_id == head.snapshot_id
        assert public.title == title
        assert Repo.get!(ArticlePublic, peer.id) == unchanged
        release = Repo.get!(DocsRelease, result.release_id)
        assert release.sealed
        tree = Repo.get!(DocsReleaseTreeSnapshot, release.tree_snapshot_id)

        assert tree.tree_json["page_snapshots"] == %{
                 doc.id => public.snapshot_id,
                 peer.id => unchanged.snapshot_id
               }

        assert Repo.get_by!(DocsReleaseArticle, release_id: release.id, article_id: doc.id).snapshot_id ==
                 public.snapshot_id

        assert Repo.get!(ArticleSnapshot, head.snapshot_id).title == head.title
        {tree.id, public.snapshot_id, title}
      end

    for {tree_id, snapshot_id, title} <- versions do
      tree = Repo.get!(DocsReleaseTreeSnapshot, tree_id)
      assert tree.tree_json["page_snapshots"][doc.id] == snapshot_id
      assert Repo.get!(ArticleSnapshot, snapshot_id).title == title
    end

    assert Repo.get!(ArticleSnapshot, original.snapshot_id).title == original.title
  end

  defp backend_pid do
    pid = Repo.one!(from(p in fragment("pg_backend_pid()"), select: fragment("?", p)))
    pid
  end

  defp wait_for_counter(holder, waiter, deadline) do
    blocked =
      Repo.exists?(
        from(p in fragment("pg_blocking_pids(?::integer)", ^waiter),
          where: fragment("? = ANY(?)", ^holder, p)
        )
      )

    unless blocked do
      assert System.monotonic_time(:millisecond) < deadline, "批量编号没有等待首个事务"
      Process.sleep(10)
      wait_for_counter(holder, waiter, deadline)
    end
  end
end
