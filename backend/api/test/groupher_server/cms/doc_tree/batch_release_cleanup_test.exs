defmodule GroupherServer.CMS.DocTree.BatchReleaseCleanupTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias CMS.Articles.Commands.SaveWorkingCopy
  alias CMS.DocTree.Commands.{BeginEdit, Enqueue, ReleaseQueue, SaveQueue}
  alias CMS.DocTree.DefaultCopy
  alias CMS.DocTree.Publish.{Affected, AlignDefault, Queue}
  alias CMS.DocTree.Publish.Queue.Dequeue

  alias CMS.Model.{
    ArticlePublic,
    ArticleWorkingCopy,
    ArticleWorkingCopyDoc,
    DocsPostPublishConflict,
    DocsQueueArticle,
    DocsReleaseArticle
  }

  defmodule RestrictFixture do
    use Ecto.Migration
    alias GroupherServer.Repo

    def install(copy_id) do
      Ecto.Migration.Runner.run(Repo, Repo.config(), 0, __MODULE__, :forward, :up, :up,
        log: false
      )

      {1, _} =
        Repo.insert_all(
          "doc_queue_cleanup_restrict",
          [
            %{working_copy_id: Ecto.UUID.dump!(copy_id)}
          ],
          prefix: "cms"
        )
    end

    def up do
      create table(:doc_queue_cleanup_restrict, prefix: "cms", primary_key: false) do
        add(
          :working_copy_id,
          references(:article_working_copies, type: :uuid, prefix: "cms", on_delete: :restrict),
          null: false
        )
      end
    end
  end

  setup do
    {site, first, _, actor} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, actor)
    ids = Enum.sort([first.id, second.id])

    entries =
      for id <- ids do
        public = Repo.get!(ArticlePublic, id)

        assert {:ok, opened} =
                 BeginEdit.execute(site, id, public.snapshot_id, actor, Ecto.UUID.generate())

        %{article_id: id, default_revision: opened.revision}
      end

    assert {:ok, queue} = Queue.read(site)

    assert {:ok, _} =
             Enqueue.execute(site, queue.queue_revision, entries, actor, Ecto.UUID.generate())

    assert {:ok, queue} = Queue.read(site)

    assert {:ok, locked} =
             Repo.transact_result(fn -> Dequeue.load_locked(site, queue, ids) end)

    %{site: site, actor: actor, queue: queue, ids: ids, locked: locked}
  end

  test "发布复用已锁文章，拒绝缺失的文章或绑定，空批次可对齐", ctx do
    assert {:ok, []} = AlignDefault.batch_align(ctx.site, [], ctx.actor)

    assert {:ok, :checked} =
             Repo.transact_result(fn ->
               assert {:ok, affected} = Affected.lock(ctx.site, ctx.ids, [])
               assert {:ok, locked} = Dequeue.load_locked(ctx.site, ctx.queue, ctx.ids, affected)
               assert locked == ctx.locked
               [id | _] = ctx.ids

               assert {:error, :invalid_doc_identity} =
                        Dequeue.load_locked(ctx.site, ctx.queue, ctx.ids, %{
                          affected
                          | articles: Map.delete(affected.articles, id)
                        })

               assert {:error, :invalid_doc_binding} =
                        Dequeue.load_locked(ctx.site, ctx.queue, ctx.ids, %{
                          affected
                          | bindings: Map.delete(affected.bindings, id)
                        })

               {:ok, :checked}
             end)
  end

  test "锁定结果按文章顺序保留绑定和默认副本，发布只清理干净的默认副本", ctx do
    [clean, edited] = ctx.locked.rows
    assert Enum.map(ctx.locked.rows, & &1.article.id) == ctx.ids

    for {row, document} <- Enum.zip(ctx.locked.rows, ctx.locked.documents) do
      assert row.binding.article_id == row.article.id
      assert row.binding.community_id == ctx.site.id
      assert document.article_id == row.article.id
      assert document.default_revision == row.default.revision
      assert document.default.title == row.default.title
    end

    assert {:ok, _} =
             SaveQueue.execute(
               ctx.site,
               ctx.queue.queue_revision,
               edited.article.id,
               edited.copy.revision,
               %{title: "Queued edit"},
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, saved} =
             SaveWorkingCopy.execute(
               edited.article,
               ctx.site,
               edited.default.id,
               %{title: "Later local edit"},
               edited.default.revision,
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(ctx.site)
    assert {:ok, %{token: token}} = CMS.Docs.Impact.preview(ctx.site, ctx.actor)
    command_id = Ecto.UUID.generate()

    publish = fn ->
      ReleaseQueue.execute(ctx.site, queue.queue_revision, ctx.actor, command_id, token)
    end

    assert {:ok, release} = publish.()
    assert {:ok, ^release} = publish.()

    for row <- ctx.locked.rows do
      refute Repo.get_by(DocsQueueArticle, queue_id: queue.id, article_id: row.article.id)
      refute Repo.get(ArticleWorkingCopy, row.copy.id)
      refute Repo.get_by(ArticleWorkingCopyDoc, working_copy_id: row.copy.id)

      member =
        Repo.get_by!(DocsReleaseArticle,
          release_id: release.release_id,
          article_id: row.article.id
        )

      assert member.snapshot_id == Repo.get!(ArticlePublic, row.article.id).snapshot_id
    end

    refute Repo.get(ArticleWorkingCopy, clean.default.id)
    refute Repo.get_by(ArticleWorkingCopyDoc, working_copy_id: clean.default.id)

    assert %{revision: revision, title: "Later local edit"} =
             Repo.get!(ArticleWorkingCopy, edited.default.id)

    assert revision == saved.revision
    assert Repo.get!(ArticlePublic, edited.article.id).title == "Queued edit"

    conflict =
      Repo.get_by!(DocsPostPublishConflict,
        collection_id: ctx.site.docs_collection_id,
        article_id: edited.article.id
      )

    assert conflict.default_revision == saved.revision
  end

  test "默认副本版本失配时整批失败，即使仍有其他队列引用", ctx do
    [first, second] = ctx.locked.rows
    stale = %{second.default | revision: second.default.revision + 1}

    assert {:error, :invalid_doc_lifecycle} =
             Repo.transact_result(fn ->
               DefaultCopy.batch_remove_if_unused(ctx.site, [first.default, stale])
             end)

    for row <- ctx.locked.rows do
      assert Repo.get!(ArticleWorkingCopy, row.default.id).revision == row.default.revision
      assert Repo.get!(ArticleWorkingCopy, row.copy.id).revision == row.copy.revision
    end
  end

  test "批量出队遇到外部引用时回滚全部成员和类型行", ctx do
    [_, blocked] = ctx.locked.rows

    RestrictFixture.install(blocked.copy.id)

    assert {:error, :work_in_use} =
             Repo.transact_result(fn ->
               assert {:ok, locked} = Dequeue.load_locked(ctx.site, ctx.queue, ctx.ids)
               Dequeue.remove_members(locked)
             end)

    for row <- ctx.locked.rows do
      assert Repo.get_by!(DocsQueueArticle, queue_id: ctx.queue.id, article_id: row.article.id).working_copy_id ==
               row.copy.id

      assert Repo.get!(ArticleWorkingCopy, row.copy.id).revision == row.copy.revision
      assert Repo.get_by!(ArticleWorkingCopyDoc, working_copy_id: row.copy.id)
    end
  end
end
