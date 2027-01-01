defmodule GroupherServer.CMS.Articles.DocSnapshotBatchTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias CMS.Articles.WorkingCopy.Snapshotter
  alias CMS.DocTree.Commands.{BeginEdit, Enqueue}
  alias CMS.DocTree.Publish.{ContentState, Queue, SiteLock}
  alias CMS.DocTree.Publish.Queue.Dequeue

  alias CMS.Model.{
    ArticleAssetRef,
    ArticlePublic,
    ArticleSnapshot,
    ArticleWorkingCopyDoc,
    PageAnnotation
  }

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

    %{site: site, ids: ids, actor: actor}
  end

  test "混合已有与新快照，按文章保留正文、资源及注解，重复冻结不再复制", ctx do
    assert {:ok, asset} =
             CMS.Assets.register_to_community(
               ctx.site,
               %{url: "https://assets.example.test/docs/batch.png", size_bytes: 32},
               ctx.actor,
               Ecto.UUID.generate()
             )

    assert {:ok, snapshots} =
             locked(ctx, fn [first, second] = rows, documents ->
               copy = second.copy

               Repo.insert!(%ArticleAssetRef{
                 working_copy_id: copy.id,
                 community_id: ctx.site.id,
                 asset_id: asset.id,
                 usage: :attachment,
                 position: 0,
                 title: "附件",
                 meta: %{"label" => "原始引用"}
               })

               Repo.insert!(%PageAnnotation{
                 working_copy_id: copy.id,
                 item_key: "note",
                 position: 0,
                 note: "批量冻结",
                 anchor: %{"start" => 1},
                 visibility: :admins_only
               })

               assert {:ok, existing} =
                        Snapshotter.freeze_locked(
                          first.article,
                          first.copy,
                          ctx.actor,
                          Ecto.UUID.generate()
                        )

               command_id = Ecto.UUID.generate()

               assert {:ok, [reused, fresh]} =
                        Snapshotter.batch_freeze_locked(rows, documents, ctx.actor, command_id)

               assert reused.id == existing.id

               assert {:ok, [^fresh, ^reused]} =
                        Snapshotter.batch_freeze_locked(
                          Enum.reverse(rows),
                          Enum.reverse(documents),
                          ctx.actor,
                          Ecto.UUID.generate()
                        )

               ids = %{first.article.id => reused.id, second.article.id => fresh.id}

               assert map_size(ids) == 2

               for row <- rows do
                 snapshot = Repo.get!(ArticleSnapshot, ids[row.article.id])
                 assert snapshot.article_id == row.article.id
                 assert snapshot.source_working_copy_id == row.copy.id
                 assert snapshot.source_revision == row.copy.revision
                 assert snapshot.body_id != row.copy.body_id
                 assert {:ok, content} = ContentState.load(row.copy)
                 assert {:ok, ^content} = ContentState.load(snapshot)

                 assert [^snapshot] =
                          Repo.all_by(ArticleSnapshot,
                            source_working_copy_id: row.copy.id,
                            source_revision: row.copy.revision
                          )
               end

               fresh = Repo.get!(ArticleSnapshot, ids[second.article.id])
               assert fresh.causation_command_id == command_id
               assert fresh.captured_by_id == ctx.actor.id

               assert [%{asset_id: id, working_copy_id: nil, meta: %{"label" => "原始引用"}}] =
                        Repo.all_by(ArticleAssetRef, snapshot_id: fresh.id)

               assert id == asset.id

               assert [%{note: "批量冻结", visibility: :admins_only, anchor: %{"start" => 1}}] =
                        Repo.all_by(PageAnnotation, snapshot_id: fresh.id)

               assert Repo.all_by(ArticleAssetRef, snapshot_id: existing.id) == []
               assert Repo.all_by(PageAnnotation, snapshot_id: existing.id) == []
               {:ok, ids}
             end)

    assert Enum.sort(Map.keys(snapshots)) == ctx.ids
  end

  test "拒绝缺少事务、错配文章和重复成员", ctx do
    assert {:error, :transaction_required} =
             Snapshotter.batch_freeze_locked([], [], ctx.actor, Ecto.UUID.generate())

    assert {:ok, []} =
             locked(ctx, fn _, _ ->
               Snapshotter.batch_freeze_locked([], [], ctx.actor, Ecto.UUID.generate())
             end)

    assert {:error, :snapshot_owner_mismatch} =
             locked(ctx, fn [first, second], documents ->
               rows = [%{first | copy: second.copy}, second]
               Snapshotter.batch_freeze_locked(rows, documents, ctx.actor, Ecto.UUID.generate())
             end)

    assert {:error, :snapshot_owner_mismatch} =
             locked(ctx, fn rows, documents ->
               Snapshotter.batch_freeze_locked(
                 rows,
                 Enum.reverse(documents),
                 ctx.actor,
                 Ecto.UUID.generate()
               )
             end)

    assert {:error, :invalid_queue_member_owner} =
             locked(ctx, fn [first, _], documents ->
               Snapshotter.batch_freeze_locked(
                 [first, first],
                 documents,
                 ctx.actor,
                 Ecto.UUID.generate()
               )
             end)
  end

  test "缺失第二篇类型扩展时整批回滚", ctx do
    assert {:ok, copies} = locked(ctx, fn rows, _ -> {:ok, Enum.map(rows, & &1.copy.id)} end)

    assert {:error, :working_copy_thread_fields_not_found} =
             locked(ctx, fn [_, second] = rows, documents ->
               {1, _} =
                 Repo.delete_all(
                   from(d in ArticleWorkingCopyDoc,
                     where: d.working_copy_id == ^second.copy.id
                   )
                 )

               Snapshotter.batch_freeze_locked(rows, documents, ctx.actor, Ecto.UUID.generate())
             end)

    for id <- copies do
      assert Repo.get_by!(ArticleWorkingCopyDoc, working_copy_id: id)
      assert Repo.all_by(ArticleSnapshot, source_working_copy_id: id) == []
    end
  end

  defp locked(ctx, fun) do
    Repo.transact_result(fn ->
      with {:ok, :acquired} <- SiteLock.acquire(ctx.site),
           {:ok, queue} <- Queue.lock_or_create(ctx.site),
           {:ok, locked} <- Dequeue.load_locked(ctx.site, queue, ctx.ids) do
        fun.(locked.rows, locked.documents)
      end
    end)
  end
end
