defmodule GroupherServer.Subs.MatchEvents do
  @moduledoc """
  已持久化的公开 Post Match 交接凭据。

      Match -> 最小事实引用 -> EventHub
  """
  use GroupherServer.EventHub

  @payload [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref]

  event(:subs_match_created,
    required: @payload,
    identity: [:match_ref],
    compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
    validator: :valid?,
    require_suboperation: true
  )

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
