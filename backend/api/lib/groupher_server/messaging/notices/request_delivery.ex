defmodule GroupherServer.Messaging.Notices.RequestDelivery do
  @moduledoc """
  按原请求事件的生命周期和收件人身份提交独立站内事实。

      CMS 请求事件 -> 原修订及收件人 -> 独立站内事实
  """

  alias GroupherServer.Messaging
  alias Messaging.{NotificationRequest, NotificationStore}

  def deliver(event) do
    with {:ok, [fact]} <- NotificationRequest.capture(event),
         {:ok, [result]} <- persist(Map.put(fact, :proof, :confirmed)) do
      {:ok, result}
    end
  end

  defp persist(%{source: {:request, :community_admin, _, _, :created, _}} = fact) do
    NotificationStore.create_admin_request_notice(fact)
  end

  defp persist(fact), do: NotificationStore.create_batch([fact])
end
