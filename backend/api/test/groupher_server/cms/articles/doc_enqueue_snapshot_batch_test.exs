defmodule GroupherServer.CMS.Articles.DocEnqueueSnapshotBatchTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Articles.WorkingCopy.Snapshotter
  alias CMS.DocTree.Commands.{BeginEdit, Enqueue}
  alias CMS.DocTree.Publish.{ContentState, Queue}

  alias CMS.Model.{
    ArticleAssetRef,
    ArticlePublic,
    ArticleSnapshot,
    ArticleWorkingCopy,
    DocsQueueArticle,
    PageAnnotation
  }

  setup do
    {site, first, _, actor} = mock_article(:doc)
    {_, second, _, _} = mock_article(:doc, site, actor)

    defaults =
      for id <- Enum.sort([first.id, second.id]) do
        public = Repo.get!(ArticlePublic, id)

        assert {:ok, opened} =
                 BeginEdit.execute(site, id, public.snapshot_id, actor, Ecto.UUID.generate())

        Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
      end

    assert {:ok, queue} = Queue.read(site)
    %{site: site, actor: actor, queue: queue, defaults: defaults}
  end

  test "逆序入队复用已有快照，独立复制新快照的附件和注解，重放保持身份", ctx do
    [first, second] = ctx.defaults

    assert {:ok, existing} =
             Repo.transact_result(fn ->
               Snapshotter.freeze_in_transaction(
                 first.id,
                 first.revision,
                 ctx.actor,
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, asset} =
             CMS.Assets.register_to_community(
               ctx.site,
               %{url: "https://assets.example.test/docs/enqueue.png", size_bytes: 32},
               ctx.actor,
               Ecto.UUID.generate()
             )

    Repo.insert!(%ArticleAssetRef{
      working_copy_id: second.id,
      community_id: ctx.site.id,
      asset_id: asset.id,
      usage: :attachment,
      position: 0,
      title: "附件",
      meta: %{"label" => "引用"}
    })

    Repo.insert!(%PageAnnotation{
      working_copy_id: second.id,
      item_key: "note",
      position: 0,
      note: "入队注解",
      anchor: %{"start" => 1},
      visibility: :admins_only
    })

    command_id = Ecto.UUID.generate()
    assert {:ok, result} = enqueue(ctx, command_id)
    members = Repo.all_by(DocsQueueArticle, queue_id: ctx.queue.id)
    assert length(members) == 2
    assert {:ok, ^result} = enqueue(ctx, command_id)
    assert Enum.sort(members) == Enum.sort(Repo.all_by(DocsQueueArticle, queue_id: ctx.queue.id))

    for default <- ctx.defaults do
      member =
        Repo.get_by!(DocsQueueArticle, queue_id: ctx.queue.id, article_id: default.article_id)

      snapshot = Repo.get!(ArticleSnapshot, member.source_snapshot_id)
      copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)
      assert snapshot.source_revision == default.revision
      assert [^snapshot] = Repo.all_by(ArticleSnapshot, source_working_copy_id: default.id)
      assert copy.article_id == default.article_id
      assert copy.scope_type == :workspace
      assert copy.scope_id == ctx.queue.id
      assert length(Enum.uniq([default.body_id, snapshot.body_id, copy.body_id])) == 3
      assert {:ok, content} = ContentState.load(default)
      assert {:ok, ^content} = ContentState.load(snapshot)
      assert {:ok, ^content} = ContentState.load(copy)

      if default.id == first.id do
        assert snapshot.id == existing.id
        assert Repo.all_by(ArticleAssetRef, working_copy_id: copy.id) == []
        assert Repo.all_by(PageAnnotation, working_copy_id: copy.id) == []
      else
        assert [%{asset_id: id, meta: %{"label" => "引用"}}] =
                 Repo.all_by(ArticleAssetRef, working_copy_id: copy.id)

        assert id == asset.id

        assert [%{note: "入队注解", visibility: :admins_only}] =
                 Repo.all_by(PageAnnotation, working_copy_id: copy.id)
      end
    end
  end

  test "末项工作区已占用时整批回滚，保留原副本与队列版本", ctx do
    [_, second] = ctx.defaults
    public = Repo.get!(ArticlePublic, second.article_id)
    scope = %{article_id: second.article_id, scope_type: :workspace, scope_id: ctx.queue.id}

    assert {:ok, orphan} =
             Repo.transact_result(fn ->
               Snapshotter.fork_snapshot_in_transaction(public.snapshot_id, scope, ctx.actor)
             end)

    assert {:error, :scope_occupied} = enqueue(ctx, Ecto.UUID.generate())
    assert Repo.all_by(DocsQueueArticle, queue_id: ctx.queue.id) == []

    assert [%{id: id}] =
             Repo.all_by(ArticleWorkingCopy, scope_id: ctx.queue.id, scope_type: :workspace)

    assert id == orphan.id
    assert {:ok, queue} = Queue.read(ctx.site)
    assert queue.queue_revision == ctx.queue.queue_revision

    for default <- ctx.defaults do
      assert Repo.all_by(ArticleSnapshot, source_working_copy_id: default.id) == []
      assert Repo.get!(ArticleWorkingCopy, default.id).revision == default.revision
    end
  end

  defp enqueue(ctx, command_id) do
    entries =
      for default <- Enum.reverse(ctx.defaults) do
        %{article_id: default.article_id, default_revision: default.revision}
      end

    Enqueue.execute(ctx.site, ctx.queue.queue_revision, entries, ctx.actor, command_id)
  end
end
