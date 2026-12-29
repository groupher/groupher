defmodule GroupherServer.Messaging.EmailAdapter do
  @moduledoc """
  隔离供应商边界。只允许本机进程参与，地址与正文仅交给隔离收件端。
  账本负责受理、故障和对账，永久保存不透明引用。

      隔离配置 -> 本机账本 -> 再次授权 -> 受理结果
  """
  alias GroupherServer.Messaging
  alias Messaging.{DeliveryProvider, DeliveryRoute}

  @doc "核对供应商、凭据和账本，缺一项立即拒绝。"
  def current do
    with {:ok, %{ledger: ledger, account: account} = config} <- DeliveryRoute.isolated_provider(),
         true <- is_pid(ledger) and node(ledger) == node() and Process.alive?(ledger),
         true <- Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/, account) do
      {:ok, config}
    else
      _ -> {:error, :provider_unavailable}
    end
  end

  @doc "在原尝试的第二次复核中读取地址，隔离收件端不参与授权决策。"
  def submit(%{ledger: ledger} = config, recipient, identity, check, reply) do
    with {:ok, ^config} <- current(),
         {:ok, response} <-
           DeliveryProvider.submit_verified(ledger, recipient, identity, check, reply, config) do
      DeliveryProvider.response(ledger, identity, response)
    else
      {:ok, _} -> {:error, :provider_unavailable}
      error -> error
    end
  end
end
