defmodule GroupherServer.Subs.MatchEvents do
  @moduledoc """
  仅用于显式隔离装配的站内 Match 事实与交接路由。

      Match -> EventHub -> 隔离站内工作项
  """
  use GroupherServer.EventHub, key: :isolated_subs_inbox, isolated: true, test_only: true

  event(:subs_match_created,
    required: [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    identity: [:match_ref],
    compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    validator: :valid?,
    require_suboperation: true
  )

  listen([:subs_match_created])

  @doc false
  @impl true
  def handle(_, _), do: {:error, {:retry, :subs_match_consumer_unwired}}

  @doc false
  def valid?(payload) do
    Enum.all?([:match_ref, :occurrence_ref, :target_ref], fn field ->
      value = Map.fetch!(payload, field)
      is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}
    end) and
      Enum.all?([:recipient_id, :scope_ref], fn field ->
        value = Map.fetch!(payload, field)
        is_integer(value) and value > 0
      end)
  end
end
