defmodule GroupherServer.Messaging.DeliveryAdmission do
  @moduledoc "邮件部署预检。仅检查本地配置，不调用供应商或消费投递。应用配置 -> 字段校验 -> 关闭或拒绝"

  @doc "读取当前应用的邮件配置，默认关闭。"
  def check do
    validate(Application.get_env(:groupher_server, :email_delivery, %{enabled: false}))
  end

  @doc "核对配置格式，当前没有授权供应商。"
  def validate(%{enabled: false}), do: {:ok, :disabled}

  def validate(%{enabled: true} = config) do
    cond do
      not present?(config[:provider]) -> {:error, :missing_provider}
      not present?(config[:account]) -> {:error, :missing_account}
      not present?(config[:credential]) -> {:error, :missing_credentials}
      true -> {:error, :provider_not_authorized}
    end
  end

  def validate(_), do: {:error, :invalid_configuration}

  defp present?(value), do: is_binary(value) and String.valid?(value) and String.trim(value) != ""
end
