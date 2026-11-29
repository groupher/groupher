defmodule GroupherServer.Test.Accounts.FrontDesk do
  @moduledoc false
  use GroupherServer.TestMate, async: false

  alias GroupherServer.{ErrorCat, FrontDesk}
  alias Helper.Cache

  @login_cache_pool :user_login
  @user_cache_pool :frontdesk_user

  setup do
    Cache.clear(@login_cache_pool)
    Cache.clear(@user_cache_pool)
    :ok
  end

  describe "[get userid]" do
    test "userid should work" do
      {:ok, user} = db_insert(:user)

      {:ok, user_id} = Accounts.FrontDesk.userid(user.login)
      assert user.id == user_id

      assert {:ok, user_id} = Cache.get(@login_cache_pool, user.login)
      assert user_id == user.id
    end
  end

  describe "[cached user]" do
    test "user caches default user by login" do
      {:ok, user} = db_insert(:user)

      assert {:error, nil} = Cache.get(@user_cache_pool, user_scope(user.login))

      assert {:ok, cached_user} = FrontDesk.resolve_user(user.login)
      assert cached_user.id == user.id

      assert {:ok, cached_user} = Cache.get(@user_cache_pool, user_scope(user.login))
      assert cached_user.id == user.id
    end

    test "read mode options preserve public/internal reads and reject unsupported options" do
      {:ok, user} = db_insert(:user)

      assert {:ok, public_user} = FrontDesk.resolve_user(user.login, mode: :public)

      assert {:ok, internal_user} =
               FrontDesk.resolve_user(user.id, mode: :internal, view: :default)

      assert {:ok, facade_user} = Accounts.front_desk_user(user.id, mode: :public)
      assert public_user.id == user.id
      assert internal_user.id == user.id
      assert facade_user.id == user.id

      for opts <- [[mode: :audit], [view: :with_author], [mode: :public, unknown: true]] do
        assert {:error,
                %ErrorCat.Error{
                  namespace: {:account, :authentication},
                  reason: :invalid_user_read_options,
                  code: 4310
                }} = FrontDesk.resolve_user(user.id, opts)
      end
    end

    test "fresh_user bypasses default user cache" do
      {:ok, user} = db_insert(:user)
      {:ok, _cached_user} = FrontDesk.resolve_user(user.login)

      {:ok, _updated} = ORM.update(user, %{nickname: "new nickname"})

      assert {:ok, cached_user} = FrontDesk.resolve_user(user.login)
      assert cached_user.nickname != "new nickname"

      assert {:ok, fresh_user} = FrontDesk.fresh_user(user.login)
      assert fresh_user.nickname == "new nickname"
      assert fresh_user.meta != nil

      assert {:ok, fresh_by_id} = FrontDesk.fresh_user(user.id)
      assert fresh_by_id.id == user.id
    end

    test "revalidate.user refreshes default user cache" do
      {:ok, user} = db_insert(:user)
      {:ok, _cached_user} = FrontDesk.resolve_user(user.login)

      {:ok, _updated} = ORM.update(user, %{nickname: "new nickname"})

      assert {:ok, refreshed_user} = FrontDesk.revalidate_user(user.login)
      assert refreshed_user.nickname == "new nickname"

      assert {:ok, cached_user} = FrontDesk.resolve_user(user.login)
      assert cached_user.nickname == "new nickname"
    end

    test "user revalidates when cached value is not a user" do
      {:ok, user} = db_insert(:user)
      {:ok, true} = Cache.put(@user_cache_pool, user_scope(user.login), %{login: user.login})

      assert {:ok, cached_user} = FrontDesk.resolve_user(user.login)
      assert cached_user.id == user.id

      assert {:ok, cached_user} = Cache.get(@user_cache_pool, user_scope(user.login))
      assert cached_user.id == user.id
    end
  end

  test "comment lookup fails closed for a non-path reference" do
    assert {:error, _reason} = FrontDesk.resolve_comment(123)
  end

  defp user_scope(login), do: "user:#{login}"
end
