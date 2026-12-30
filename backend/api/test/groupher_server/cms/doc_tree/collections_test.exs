defmodule GroupherServer.CMS.DocTree.CollectionsTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Docs.Collections
  alias CMS.DocTree.Publish.Queue
  alias CMS.Model.DocsCollection

  test "默认集合只创建一次，选择和切换不改变原集合" do
    {:ok, community} = mock_community()
    assert {:ok, primary} = Collections.default(community)
    assert {:ok, ^primary} = Collections.ensure_default(community)
    assert {:ok, cloud} = Collections.create(primary, %{slug: "cloud", title: "Cloud"})
    assert {:ok, ^primary} = Collections.default(community)
    assert {:ok, ^cloud} = Collections.by_slug(community, "cloud")
    assert {:ok, ^cloud} = Collections.set_default(primary, cloud.docs_collection_id)
    assert {:ok, ^cloud} = Collections.ensure_default(community)
    assert {:ok, ^primary} = Collections.target(cloud, primary.docs_collection_id)
    assert {:ok, [_, _]} = Collections.list(community)

    assert {:error, %Ecto.Changeset{}} =
             Collections.create(primary, %{slug: "cloud", title: "Duplicate"})
  end

  test "未指定、跨社区、已归档集合都不能作为队列目标" do
    {:ok, a} = mock_community()
    {:ok, b} = mock_community()
    {:ok, primary} = Collections.ensure_default(a)
    {:ok, peer} = Collections.ensure_default(b)
    {:ok, other} = Collections.create(a, %{slug: "cloud", title: "Cloud"})
    assert {:error, _} = Queue.read(a)
    assert {:error, _} = Collections.set_default(a, peer.docs_collection_id)
    assert {:ok, ^primary} = Collections.default(a)
    other_id = other.docs_collection_id

    Repo.get!(DocsCollection, other_id)
    |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second))
    |> Repo.update!()

    for id <- [nil, "bad", Ecto.UUID.generate(), peer.docs_collection_id, other_id] do
      assert {:error, :invalid_docs_collection} = Collections.target(a, id)
      assert {:error, _} = Queue.read(%{a | docs_collection_id: id})
    end

    assert {:ok, [_]} = Collections.list(a)
  end
end
