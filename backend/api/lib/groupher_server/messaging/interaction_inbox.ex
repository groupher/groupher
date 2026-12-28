defmodule GroupherServer.Messaging.InteractionInbox do
  @moduledoc """
  统一互动站内投影。只接收 CMS 已核验的原发生和本人范围。

      互动原发生 -> 原收件人锁 -> 站内事实和聚合展示
  """

  alias GroupherServer.{Messaging, Repo}
  alias Messaging.NotificationStore

  @doc "同一批内有撤销时，原事实终局优先于任何迟到的创建。"
  def deliver_in_transaction(rows) when is_list(rows) and length(rows) <= 200 do
    if Repo.in_transaction?() do
      with {:ok, entries} <- events(rows) do
        NotificationStore.interaction_batch(entries)
      end
    else
      {:error, :transaction_required}
    end
  end

  defp events(rows) do
    Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, events} ->
      case event(row) do
        {:ok, event} -> {:cont, {:ok, [event | events]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp event(%{
         role: type,
         target_type: target_type,
         target_ref: target,
         fact_ref: ref,
         recipient_id: recipient,
         actor_id: actor,
         scope: scope,
         occurred_at: time,
         proof: proof
       })
       when type in [:upvote, :collect] and proof in [:confirmed, :withdrawn] and
              actor != recipient do
    {:ok,
     %{
       recipient_id: recipient,
       actor_id: actor,
       scope: scope,
       source: {type, ref, target_type, target},
       occurred_at: time,
       proof: proof
     }}
  end

  defp event(_), do: {:error, :interaction_inbox_unverified}
end
