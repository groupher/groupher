defmodule GroupherServer.CMS.Docs.Commands.CollectionCommandsTest do
  use GroupherServer.TestMate, async: false

  alias CMS.Docs.Collections
  alias CMS.Model.CommunityAdmin

  test "普通登录用户不能创建集合或切换默认入口" do
    {:ok, owner} = db_insert(:user)
    {:ok, viewer} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, primary} = Collections.default(community)
    {:ok, alternate} = Collections.create(community, %{slug: "alternate", title: "Alternate"})

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             CMS.create_docs_collection(
               community,
               %{slug: "denied", title: "Denied"},
               viewer,
               Ecto.UUID.generate()
             )

    assert {:error, %ErrorCat.Error{reason: :permission_denied}} =
             CMS.set_default_docs_collection(
               community,
               alternate.docs_collection_id,
               viewer,
               Ecto.UUID.generate()
             )

    assert {:error, :invalid_docs_collection} = Collections.by_slug(community, "denied")
    assert {:ok, ^primary} = Collections.default(community)
  end

  test "配置权限撤销后，两条已提交命令的重放都拒绝返回集合" do
    {:ok, owner} = db_insert(:user)
    {:ok, community} = mock_community(owner)
    {:ok, editor} = db_insert(:user)

    admin =
      %CommunityAdmin{}
      |> CommunityAdmin.changeset(%{
        user_id: editor.id,
        community_id: community.id,
        permissions: %{"doc.queue.configure" => true}
      })
      |> Repo.insert!()

    attrs = %{slug: "cloud", title: "Cloud"}
    create_id = Ecto.UUID.generate()
    default_id = Ecto.UUID.generate()

    assert {:ok, %{id: id, slug: "cloud", title: "Cloud"} = collection} =
             CMS.create_docs_collection(community, attrs, editor, create_id)

    assert {:ok, ^collection} = CMS.set_default_docs_collection(community, id, editor, default_id)
    assert {:ok, ^collection} = CMS.create_docs_collection(community, attrs, editor, create_id)
    assert {:ok, ^collection} = CMS.set_default_docs_collection(community, id, editor, default_id)

    admin
    |> CommunityAdmin.changeset(%{permissions: %{}})
    |> Repo.update!()

    assert {:error, %CMS.Gate.Decision{allowed: false, primary: %{reason: :permission_denied}}} =
             CMS.create_docs_collection(community, attrs, editor, create_id)

    assert {:error, %CMS.Gate.Decision{allowed: false, primary: %{reason: :permission_denied}}} =
             CMS.set_default_docs_collection(community, id, editor, default_id)
  end
end
