defmodule GroupherServer.CMS.DocTree.SnapshotScopeTest do
  use GroupherServer.TestMate, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias CMS.DocTree.Commands.{BeginEdit, Enqueue, RestoreSnapshot, SaveQueue}
  alias CMS.DocTree.Publication.Query
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.{ArticlePublic, ArticleWorkingCopy, DocsQueueArticle, DocsTreeNode}

  setup do
    {primary, doc, _, owner} = mock_article(:doc)
    {:ok, cloud} = CMS.Docs.Collections.create(primary, %{title: "Cloud", slug: "cloud"})
    public = Repo.get!(ArticlePublic, doc.id)

    assert {:ok, opened} =
             BeginEdit.execute(primary, doc.id, public.snapshot_id, owner, Ecto.UUID.generate())

    default = Repo.get!(ArticleWorkingCopy, opened.working_copy_id)
    %{primary: primary, cloud: cloud, owner: owner, public: public, default: default}
  end

  test "共享文章的另一集合候选不能通过历史列表、直达或恢复读取", f do
    add_draft_position(f.cloud, f.default.article_id)
    id = f.default.article_id
    assert {:ok, queue} = Queue.read(f.cloud)

    assert {:ok, queued} =
             Enqueue.execute(
               f.cloud,
               queue.queue_revision,
               [%{article_id: id, default_revision: f.default.revision}],
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, queue} = Queue.read(f.cloud)
    member = Repo.get_by!(DocsQueueArticle, queue_id: queue.id, article_id: id)
    copy = Repo.get!(ArticleWorkingCopy, member.working_copy_id)

    assert {:ok, saved} =
             SaveQueue.execute(
               f.cloud,
               queued.queue_revision,
               id,
               copy.revision,
               %{title: "Cloud private candidate"},
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, candidate} =
             Repo.transact(fn ->
               CMS.Articles.WorkingCopy.Snapshotter.freeze_in_transaction(
                 copy.id,
                 saved.working_copy_revision,
                 f.owner,
                 Ecto.UUID.generate()
               )
             end)

    assert {:ok, history} =
             Query.snapshots(f.primary, f.owner, id, %{snapshot_id: f.public.snapshot_id})

    assert history.page.id == f.public.snapshot_id
    refute Enum.any?(history.items, &(&1.id == candidate.id))

    assert {:error, :docs_publication_unavailable} =
             Query.snapshots(f.primary, f.owner, id, %{snapshot_id: candidate.id})

    assert {:error, _} = restore(f.primary, f, candidate.id, Ecto.UUID.generate())
    assert Repo.get!(ArticleWorkingCopy, f.default.id) == f.default
  end

  test "恢复与重放均要求文章仍属于目标集合", f do
    id = f.default.article_id
    assert {:error, _} = restore(f.cloud, f, f.public.snapshot_id, Ecto.UUID.generate())
    assert Repo.get!(ArticleWorkingCopy, f.default.id) == f.default

    add_draft_position(f.cloud, id)
    command = Ecto.UUID.generate()
    assert {:ok, restored} = restore(f.cloud, f, f.public.snapshot_id, command)
    assert {:ok, ^restored} = restore(f.cloud, f, f.public.snapshot_id, command)

    collection_id = f.cloud.docs_collection_id
    Repo.delete_all(from(n in DocsTreeNode, where: n.collection_id == ^collection_id))
    assert {:error, _} = restore(f.cloud, f, f.public.snapshot_id, command)
    assert Repo.get!(ArticleWorkingCopy, f.default.id).revision == restored.revision
  end

  defp restore(site, f, snapshot_id, command) do
    RestoreSnapshot.execute(
      site,
      f.default.article_id,
      snapshot_id,
      f.default.id,
      f.default.revision,
      f.owner,
      command
    )
  end

  defp add_draft_position(site, article_id) do
    Enum.reduce([:tab, :group, :page], nil, fn type, parent ->
      attrs = %{
        community_id: site.id,
        collection_id: site.docs_collection_id,
        stage: :draft,
        node_id: Ecto.UUID.generate(),
        parent_node_id: parent,
        type: type,
        title: "Cloud",
        index: 0,
        doc_id: if(type == :page, do: article_id)
      }

      Repo.insert!(DocsTreeNode.changeset(%DocsTreeNode{}, attrs)).node_id
    end)
  end
end
