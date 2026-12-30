defmodule GroupherServer.CMS.DocTree.ArchivedCollectionTest do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.FrontDesk
  alias Test.DocsPublicReadFixture
  alias CMS.Articles.MutationLock
  alias CMS.Docs.Collections
  alias CMS.DocTree.Publish.Affected
  alias CMS.Model.{ArticleBinding, DocsCollection, DocsTreeNode}

  test "归档镜像保留绑定和公开节点，但不再提供匿名入口或阻止其他集合撤下文章" do
    {primary, doc, _, owner} = mock_article(:doc)
    {:ok, peer} = mock_community(owner)
    {:ok, peer} = Collections.ensure_default(peer)
    {:ok, mirror} = Collections.create(peer, %{slug: "mirror", title: "Mirror"})
    binding = DocsPublicReadFixture.publish_peer(doc, mirror)
    path = %{community: peer.slug, thread: :doc, inner_id: binding.inner_id}
    primary_binding = Repo.get_by!(ArticleBinding, article_id: doc.id, community_id: primary.id)
    primary_path = %{community: primary.slug, thread: :doc, inner_id: primary_binding.inner_id}

    assert {:ok, %{id: id}} = FrontDesk.article(path)
    assert id == doc.id
    assert {:ok, shared} = published_elsewhere(primary, id)
    assert shared == MapSet.new([id])

    DocsCollection
    |> Repo.get!(mirror.docs_collection_id)
    |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second))
    |> Repo.update!()

    assert Repo.get_by!(ArticleBinding, article_id: id, community_id: peer.id) == binding

    assert Repo.get_by!(DocsTreeNode,
             collection_id: mirror.docs_collection_id,
             doc_id: id,
             stage: :public,
             type: :page
           )

    assert {:error, %ErrorCat.Error{reason: :article_not_found}} = FrontDesk.article(path)
    assert {:ok, %{id: ^id}} = FrontDesk.article(primary_path)
    assert {:ok, shared} = published_elsewhere(primary, id)
    assert shared == MapSet.new()
  end

  defp published_elsewhere(community, id) do
    Repo.transact(fn ->
      with {:ok, :pass} <- MutationLock.lock_article_rows([id]) do
        Affected.published_elsewhere(community, [id])
      end
    end)
  end
end
