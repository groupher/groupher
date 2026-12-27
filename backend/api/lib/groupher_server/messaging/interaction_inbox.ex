defmodule GroupherServer.Messaging.InteractionInbox do
  @moduledoc """
  隔离装配的互动站内投影。只接收 CMS 已核验的原发生和本人范围。

      互动原发生 -> 原收件人锁 -> 站内事实和聚合展示
  """

  alias GroupherServer.{Messaging, Repo}
  alias Messaging.NotificationStore

  @test_build Application.compile_env(:groupher_server, :env) == :test

  @doc "同一批内有撤销时，原事实终局优先于任何迟到的创建。"
  def deliver_in_transaction(rows) when is_list(rows) and length(rows) <= 200 do
    if @test_build and Repo.in_transaction?() and
         Application.get_env(:groupher_server, :interaction_inbox_joint, false) do
      with {:ok, entries} <- events(rows),
           {:ok, result} <- NotificationStore.interaction_batch(entries) do
        {:ok, %{result: result, user_ids: []}}
      end
    else
      {:error, :interaction_inbox_disabled}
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
