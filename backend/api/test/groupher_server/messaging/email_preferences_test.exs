defmodule GroupherServer.Test.Messaging.EmailPreferencesTest do
  use ExUnit.Case, async: false
  import GroupherServer.Support.Factory
  alias GroupherServer.{Repo, Messaging}
  alias Messaging.DeliveryRoute
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo)
    {:ok, user} = db_insert(:user, %{email: "email-test@example.invalid"})
    previous = Application.get_env(:groupher_server, :email_delivery)

    on_exit(fn ->
      if previous do
        Application.put_env(:groupher_server, :email_delivery, previous)
      else
        Application.delete_env(:groupher_server, :email_delivery)
      end
    end)

    config = %{
      enabled: true,
      provider: "isolated",
      account: "local",
      credential: "local",
      sink: self()
    }

    Application.put_env(:groupher_server, :email_delivery, config)
    %{user: user, config: config}
  end

  test "验证与启用分别授权，关闭和旧修订不能复活授权", %{user: user} do
    id = user.id
    assert {:ok, %{verified: false, enabled: false, revision: 0}} = DeliveryRoute.preferences(id)
    assert {:error, :route_denied} = DeliveryRoute.set_enabled(id, true, 0)
    assert {:ok, %{requested: true}} = DeliveryRoute.request_verification(id)
    assert_receive {:email_verification, "email-test@example.invalid", token}

    assert {:ok, %{verified: true, enabled: false, revision: revision}} =
             DeliveryRoute.confirm_verification(id, token)

    assert {:error, :invalid_challenge} = DeliveryRoute.confirm_verification(id, token)

    assert {:ok, %{enabled: true, revision: enabled}} =
             DeliveryRoute.set_enabled(id, true, revision)

    assert {:ok, %{enabled: false}} = DeliveryRoute.set_enabled(id, false, enabled)
    assert {:error, :stale_route} = DeliveryRoute.set_enabled(id, true, revision)
  end

  test "缺凭据拒绝，换址再换回仍失效", %{user: user, config: config} do
    Application.put_env(:groupher_server, :email_delivery, Map.delete(config, :credential))
    assert {:error, :provider_unavailable} = DeliveryRoute.request_verification(user.id)
    refute_received {:email_verification, _, _}
    Application.put_env(:groupher_server, :email_delivery, config)
    assert {:ok, _} = DeliveryRoute.request_verification(user.id)
    assert_receive {:email_verification, _, token}
    changed = Repo.update!(Ecto.Changeset.change(user, email: "other@example.invalid"))
    Repo.update!(Ecto.Changeset.change(changed, email: user.email))
    assert {:error, :invalid_challenge} = DeliveryRoute.confirm_verification(user.id, token)
  end
end
