defmodule GroupherServer.Test.CMS.PrivateMembers do
  use GroupherServer.TestMate, async: false

  alias GroupherServer.CMS

  test "原成员撤销后同一用户再次加入不能复用旧实例" do
    {:ok, owner} = db_insert(:user)
    {:ok, reader} = db_insert(:user)
    {:ok, site} = mock_community(owner)
    initial = %{action: :private, user_id: 0, member_id: 0, boundary: 0}

    assert {:error, _} =
             CMS.update_private_membership(site, reader, Ecto.UUID.generate(), initial)

    assert {:ok, %{boundary: 1}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), initial)

    assert {:error, _} = CMS.check_resource_access(nil, :read, site)
    assert {:error, _} = CMS.check_resource_access(reader, :read, site)
    grant = %{initial | action: :grant, user_id: reader.id, boundary: 1}
    command = Ecto.UUID.generate()

    assert {:ok, %{receipt: %{"member_id" => id}, boundary: 2}} =
             CMS.update_private_membership(site, owner, command, grant)

    assert {:ok, _} = CMS.check_resource_access(reader, :read, site)
    assert {:ok, :eligible} = CMS.verify_private_membership(site.id, reader.id, 2, id)
    revoke = %{grant | action: :revoke, member_id: id, boundary: 2}

    assert {:ok, %{boundary: 3}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), revoke)

    assert {:error, _} = CMS.check_resource_access(reader, :read, site)

    assert {:ok, %{receipt: %{"member_id" => ^id}, boundary: 3}} =
             CMS.update_private_membership(site, owner, command, grant)

    assert {:error, _} = CMS.check_resource_access(reader, :read, site)

    assert {:ok, %{receipt: %{"member_id" => renewed}, boundary: 4}} =
             CMS.update_private_membership(site, owner, Ecto.UUID.generate(), %{
               grant
               | boundary: 3
             })

    refute id == renewed
    assert {:error, _} = CMS.verify_private_membership(site.id, reader.id, 2, id)
    assert {:error, _} = CMS.verify_private_membership(site.id, reader.id, 2, renewed)
    assert {:ok, :eligible} = CMS.verify_private_membership(site.id, reader.id, 4, renewed)
  end
end
