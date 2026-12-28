defmodule GroupherServer.Accounts.PublicAuthorTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Accounts
  alias Accounts.{Model.User, PublicAuthor}

  test "only the same author in the same installation and root shares a signature" do
    root = Ecto.UUID.generate()
    author = %User{id: 23, type: :anonymous, login: "internal", avatar: "avatar"}
    assert {:ok, signature} = PublicAuthor.project(author, 4, root)

    assert %{type: :anonymous, nickname: "匿名", avatar: avatar, opaque_author_key: key} =
             signature

    assert avatar == PublicAuthor.anonymous_avatar()
    assert {:ok, ^signature} = PublicAuthor.project(%{author | avatar: "private-avatar"}, 4, root)
    assert map_size(signature) == 4
    assert {:ok, ^signature} = PublicAuthor.project(author, 4, root)

    for {user, installation, post} <- [
          {author, 4, Ecto.UUID.generate()},
          {author, 5, root},
          {%{author | id: 24}, 4, root}
        ] do
      assert {:ok, %{opaque_author_key: other}} = PublicAuthor.project(user, installation, post)
      refute key == other
    end

    assert {:error, :public_author_scope_missing} = PublicAuthor.project(author, nil, root)
  end

  test "registered authors retain their public account handle" do
    author = %User{login: "reader", email: "private"}

    assert {:ok, %{type: :registered, login: "reader"} = signature} =
             PublicAuthor.project(author, nil, nil)

    refute Map.has_key?(signature, :email)
  end
end
