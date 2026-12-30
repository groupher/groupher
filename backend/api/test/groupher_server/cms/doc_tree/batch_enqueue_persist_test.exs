defmodule GroupherServer.CMS.DocTree.BatchEnqueuePersistTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Articles.Commands.SaveWorkingCopy
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, Dequeue, Enqueue}
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    Article,
    ArticleSnapshot,
    ArticleWorkingCopy,
    DocsQueueArticle,
    DocsQueueArticleContributor,
    DocsQueueTreeChange,
    DocsQueueTreeContributor
  }

  setup do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, site} = CMS.Docs.Collections.ensure_default(community)
    tab = create(site, owner, %{type: :tab, title: "Docs"})
    group = create(site, owner, %{type: :group, title: "Guide", parent_node_id: tab.node_id})

    pages =
      for title <- ~w(First Second) do
        page = create(site, owner, %{type: :page, title: title, parent_node_id: group.node_id})
        work = Repo.get!(ArticleWorkingCopy, page.working_copy_id)
        attrs = %{title: title, body_bag: mock_body_bag(mock_rich_text(title))}

        assert {:ok, saved} =
                 SaveWorkingCopy.execute(
                   Repo.get!(Article, page.article_id),
                   site,
                   work.id,
                   attrs,
                   work.revision,
                   owner,
                   Ecto.UUID.generate()
                 )

        {page, %{article_id: page.article_id, default_revision: saved.revision}}
      end

    {:ok, queue} = Queue.read(site)
    %{site: site, owner: owner, queue: queue, pages: pages, parents: [tab.node_id, group.node_id]}
  end

  test "批量写入保留逐篇版本和字段贡献者，重放与部分撤销只影响目标成员", ctx do
    entries = Enum.map(ctx.pages, &elem(&1, 1)) |> Enum.reverse()
    command = Ecto.UUID.generate()

    enqueue = fn ->
      Enqueue.execute(ctx.site, ctx.queue.queue_revision, entries, ctx.owner, command)
    end

    assert {:ok, result} = enqueue.()
    assert result.queue_revision == ctx.queue.queue_revision + 1
    assert {:ok, ^result} = enqueue.()
    queue_id = ctx.queue.id
    members = Repo.all_by(DocsQueueArticle, queue_id: queue_id)
    assert length(members) == 2

    for entry <- entries do
      member = Enum.find(members, &(&1.article_id == entry.article_id))
      assert member.enqueued_by_id == ctx.owner.id

      assert member.base_publication_revision ==
               Repo.get!(Article, entry.article_id).doc_publication_revision

      snapshot = Repo.get!(ArticleSnapshot, member.source_snapshot_id)
      assert snapshot.source_revision == entry.default_revision
      assert snapshot.article_id == entry.article_id

      assert [%{user_id: user}] =
               Repo.all_by(DocsQueueArticleContributor,
                 queue_id: queue_id,
                 article_id: entry.article_id
               )

      assert user == ctx.owner.id
    end

    [{first, _}, {second, _}] = ctx.pages
    nodes = ctx.parents ++ [first.node_id, second.node_id]
    assert_tree(ctx, nodes)

    assert {:ok, removed} =
             Dequeue.execute(
               ctx.site,
               result.queue_revision,
               [first.article_id],
               nil,
               ctx.owner,
               Ecto.UUID.generate()
             )

    assert removed.queue_revision == result.queue_revision + 1
    assert_tree(ctx, ctx.parents ++ [second.node_id])
    assert [%{article_id: id}] = Repo.all_by(DocsQueueArticleContributor, queue_id: queue_id)
    assert id == second.article_id

    assert {:ok, _} =
             Dequeue.execute(
               ctx.site,
               removed.queue_revision,
               [second.article_id],
               nil,
               ctx.owner,
               Ecto.UUID.generate()
             )

    assert_tree(ctx, [])
    assert Repo.all_by(DocsQueueArticle, queue_id: queue_id) == []
    assert Repo.all_by(DocsQueueArticleContributor, queue_id: queue_id) == []
  end

  defp assert_tree(ctx, expected) do
    changes = Repo.all_by(DocsQueueTreeChange, queue_id: ctx.queue.id)
    authors = Repo.all_by(DocsQueueTreeContributor, queue_id: ctx.queue.id)
    assert Enum.sort(Enum.map(changes, & &1.node_id)) == Enum.sort(expected)
    assert Enum.all?(changes, &(&1.collection_id == ctx.site.docs_collection_id))
    assert Enum.all?(authors, &(&1.user_id == ctx.owner.id))

    assert Enum.sort(
             Enum.map(Enum.filter(authors, &(&1.field_name == "existence")), & &1.node_id)
           ) ==
             Enum.sort(expected)

    assert Enum.all?(authors, &(&1.node_id in expected))
  end

  defp create(site, owner, attrs) do
    {:ok, queue} = Queue.read(site)

    assert {:ok, node} =
             CreateWorkspaceNode.execute(
               site,
               queue.tree_lock_version,
               attrs,
               owner,
               Ecto.UUID.generate()
             )

    node
  end
end
