defmodule GroupherServer.Messaging.DeliveryAdmissionTest do
  use ExUnit.Case, async: true

  alias GroupherServer.Messaging
  alias Messaging.DeliveryAdmission

  test "仅明确关闭通过，完整占位配置也不能授权供应商" do
    assert {:ok, :disabled} = DeliveryAdmission.validate(%{enabled: false})
    assert {:error, :invalid_configuration} = DeliveryAdmission.validate(%{enabled: "true"})
    config = %{enabled: true, provider: "fixture", account: "test", credential: "placeholder"}
    assert {:error, :missing_provider} = DeliveryAdmission.validate(Map.delete(config, :provider))
    assert {:error, :missing_account} = DeliveryAdmission.validate(%{config | account: ""})

    for credential <- [nil, "  ", false, <<255>>] do
      assert {:error, :missing_credentials} =
               DeliveryAdmission.validate(%{config | credential: credential})
    end

    assert {:error, :provider_not_authorized} = DeliveryAdmission.validate(config)
  end
end
