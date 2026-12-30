defmodule GroupherServer.CMS.Docs.Commands.MirrorPageTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.FrontDesk
  alias CMS.Docs.{Collections, Impact}
  alias CMS.Docs.Commands.MirrorPage
  alias CMS.DocTree.Commands.{CreateWorkspaceNode, ReleaseQueue}
  alias CMS.DocTree.Publish.Queue

  alias CMS.Model.{
    ArticleBinding,
    ArticlePublic,
    ArticleWorkingCopy,
    BindingInstance,
    CommunityAdmin,
    DocsQueueArticle,
    DocsQueueTreeChange,
    DocsTreeNode
  }

  setup do
    {source, doc, _, owner} = mock_article(:doc)
    {:ok, target} = mock_community(owner)
    {:ok, target} = Collections.ensure_default(target)
    {parent, revision} = create_parent(target, owner)

    attrs = %{
      article_id: doc.id,
      source_community: source.slug,
      source_collection_id: source.docs_collection_id,
      parent_node_id: parent
    }

    %{source: source, target: target, doc: doc, owner: owner, attrs: attrs, revision: revision}
  end

  test "跨社区镜像只入队目录，确认受众后复用原公开头", f do
    public = Repo.get!(ArticlePublic, f.doc.id)
    copies = Repo.all(from(w in ArticleWorkingCopy, where: w.article_id == ^f.doc.id))
    command_id = Ecto.UUID.generate()

    assert {:ok, result} =
             MirrorPage.execute(f.target, f.revision, f.attrs, f.owner, command_id)

    assert result.article_id == f.doc.id
    assert result.working_copy_id == nil
    assert result.tree_revision == f.revision + 1

    binding = Repo.get_by!(ArticleBinding, community_id: f.target.id, article_id: f.doc.id)
    assert is_integer(binding.inner_id)
    assert Repo.get_by!(BindingInstance, physical_binding_id: binding.id).closed_at == nil

    path = %{community: f.target.slug, thread: :doc, inner_id: binding.inner_id}
    assert {:error, %ErrorCat.Error{reason: :article_not_found}} = FrontDesk.article(path)
    assert Repo.get!(ArticlePublic, f.doc.id) == public
    assert Repo.all(from(w in ArticleWorkingCopy, where: w.article_id == ^f.doc.id)) == copies
    assert {:ok, queue} = Queue.read(f.target)
    refute Repo.get_by(DocsQueueArticle, queue_id: queue.id, article_id: f.doc.id)
    change = Repo.get_by!(DocsQueueTreeChange, queue_id: queue.id, node_id: result.node_id)
    assert change.target["doc_id"] == f.doc.id
    assert change.target["parent_node_id"] == f.attrs.parent_node_id

    assert {:ok, ^result} =
             MirrorPage.execute(f.target, f.revision, f.attrs, f.owner, command_id)

    assert {:error, :docs_mirror_already_exists} =
             MirrorPage.execute(
               f.target,
               result.tree_revision,
               f.attrs,
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:ok, ^queue} = Queue.read(f.target)

    assert {:error, :docs_impact_confirmation_required} =
             ReleaseQueue.execute(f.target, queue.queue_revision, f.owner, Ecto.UUID.generate())

    assert {:ok, %{token: token}} = Impact.preview(f.target, f.owner)
    assert is_binary(token)

    assert {:ok, _} =
             ReleaseQueue.execute(
               f.target,
               queue.queue_revision,
               f.owner,
               Ecto.UUID.generate(),
               token
             )

    assert {:ok, article} = FrontDesk.article(path)
    assert article.id == f.doc.id
    assert Repo.get!(ArticlePublic, f.doc.id).snapshot_id == public.snapshot_id
  end

  test "同社区不同集合复用绑定和编号，错误来源与父节点不留下写入", f do
    {:ok, other} = Collections.create(f.source, %{slug: "other", title: "Other"})
    {parent, revision} = create_parent(other, f.owner)
    attrs = %{f.attrs | parent_node_id: parent}
    binding = Repo.get_by!(ArticleBinding, community_id: f.source.id, article_id: f.doc.id)
    assert {:ok, queue} = Queue.read(other)

    assert {:error, :invalid_docs_mirror} =
             MirrorPage.execute(
               other,
               revision,
               %{attrs | source_collection_id: other.docs_collection_id},
               f.owner,
               Ecto.UUID.generate()
             )

    assert {:error, _} =
             MirrorPage.execute(other, revision, f.attrs, f.owner, Ecto.UUID.generate())

    assert {:ok, ^queue} = Queue.read(other)
    refute Repo.get_by(DocsTreeNode, collection_id: other.docs_collection_id, doc_id: f.doc.id)

    assert {:ok, result} =
             MirrorPage.execute(other, revision, attrs, f.owner, Ecto.UUID.generate())

    assert result.article_id == f.doc.id

    assert Repo.get_by!(ArticleBinding, community_id: f.source.id, article_id: f.doc.id) ==
             binding
  end

  test "仅有目标写权限或缺少源镜像授权时拒绝，重放也复核两侧权限", f do
    {:ok, editor} = db_insert(:user)
    grant_write(f.target, editor)
    command_id = Ecto.UUID.generate()

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             MirrorPage.execute(f.target, f.revision, f.attrs, editor, command_id)

    source_admin = grant_write(f.source, editor)

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             MirrorPage.execute(f.target, f.revision, f.attrs, editor, command_id)

    refute Repo.get_by(ArticleBinding, community_id: f.target.id, article_id: f.doc.id)
    permissions = Map.put(source_admin.permissions, "article.mirror", true)

    source_admin =
      source_admin
      |> CommunityAdmin.changeset(%{permissions: permissions})
      |> Repo.update!()

    assert {:ok, _} = MirrorPage.execute(f.target, f.revision, f.attrs, editor, command_id)
    assert {:ok, queue} = Queue.read(f.target)

    source_admin
    |> CommunityAdmin.changeset(%{permissions: %{"doc.queue.write" => true}})
    |> Repo.update!()

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             MirrorPage.execute(f.target, f.revision, f.attrs, editor, command_id)

    assert {:ok, ^queue} = Queue.read(f.target)
  end

  defp grant_write(community, actor) do
    %CommunityAdmin{}
    |> CommunityAdmin.changeset(%{
      user_id: actor.id,
      community_id: community.id,
      permissions: %{"doc.queue.write" => true}
    })
    |> Repo.insert!()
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
end
