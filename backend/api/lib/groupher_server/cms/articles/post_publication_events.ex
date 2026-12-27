defmodule GroupherServer.CMS.Articles.PostPublicationEvents do
  @moduledoc """
  公开 Post 的原发生定向给隔离的 Subs 来源入口。

      P1 -> post_first_visible -> Subs 来源工作
  """

  use GroupherServer.EventHub, key: :subs_post_publication, isolated: true, test_only: true

  alias GroupherServer.CMS
  alias CMS.Articles.PostPublicationScan

  @payload [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  event(:post_first_visible,
    required: @payload,
    identity: [:occurrence_ref],
    compare: [:target_ref, :scope_ref, :selection_ref, :community_ref],
    validator: :valid?,
    require_suboperation: true
  )

  event(:subs_post_scan_page,
    required: [:source_event_id, :occurrence_ref, :after_condition_id],
    identity: [:source_event_id, :after_condition_id],
    compare: [:occurrence_ref],
    validator: :valid_page?,
    require_suboperation: true
  )

  listen([:post_first_visible, :subs_post_scan_page])

  @doc false
  @impl true
  def handle(event, _), do: PostPublicationScan.run(event)

  @doc false
  def valid_page?(payload) do
    Enum.all?([payload.source_event_id, payload.occurrence_ref], &uuid?/1) and
      is_integer(payload.after_condition_id) and payload.after_condition_id > 0
  end

  @doc false
  def valid?(payload) do
    Enum.all?([:occurrence_ref, :target_ref, :selection_ref], fn field ->
      uuid?(Map.fetch!(payload, field))
    end) and is_integer(payload.scope_ref) and payload.scope_ref > 0 and
      is_binary(payload.community_ref) and String.trim(payload.community_ref) != ""
  end

  defp uuid?(value), do: is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}
end
