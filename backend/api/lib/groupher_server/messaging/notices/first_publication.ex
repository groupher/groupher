defmodule GroupherServer.Messaging.Notices.FirstPublication do
  @moduledoc """
  只按 CMS 发布事务冻结的独立发生与名单认领管理员通知。

      CMS 首发事件 -> 原发生与名单 -> 首发快照及站内事实
  """

  alias GroupherServer.{CMS, Messaging}
  alias Messaging.NotificationSnapshot

  def deliver(%CMS.Outbox.Event{data: %{"occurrence_ref" => ref, "occurred_at" => time}} = event)
      when is_binary(time) do
    with {:ok, occurred_at, 0} <- DateTime.from_iso8601(time),
         {:ok, ^ref} <- Ecto.UUID.cast(ref) do
      NotificationSnapshot.persist_publication(event, %{
        proof: :confirmed,
        occurrence_ref: ref,
        occurred_at: occurred_at
      })
      |> delivery_result()
    else
      _ -> {:error, :invalid_first_publication_notice}
    end
  end

  def deliver(_), do: {:error, :invalid_first_publication_notice}

  defp delivery_result({:error, :invalid_snapshot}) do
    {:error, :invalid_first_publication_notice}
  end

  defp delivery_result(result), do: result
end
