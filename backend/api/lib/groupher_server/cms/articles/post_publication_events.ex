defmodule GroupherServer.CMS.Articles.PostPublicationEvents do
  @moduledoc """
  公开 Post 的原发生定向给隔离的 Subs 来源入口。

      P1 -> post_first_visible -> Subs 来源工作
  """

  use GroupherServer.EventHub, key: :subs_post_publication, isolated: true

  alias GroupherServer.CMS
  alias CMS.Articles.PostPublicationScan

  @payload [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  event(:post_first_visible,
    required: @payload,
    optional: [:recovery_deadline, :private_boundary],
    identity: [:occurrence_ref],
    compare: [
      :target_ref,
      :scope_ref,
      :selection_ref,
      :community_ref,
      :recovery_deadline,
      :private_boundary
    ],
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

  event(:subs_post_restored,
    required: [:source_event_id, :restore_ref, :lifecycle_version, :cursor],
    identity: [:source_event_id, :restore_ref, :cursor],
    compare: [:lifecycle_version],
    validator: :valid_restore?,
    require_suboperation: true
  )

  event(:subs_post_recovery_match,
    required: [:page_id, :match_ref],
    identity: [:page_id, :match_ref],
    compare: [],
    validator: :valid_recovery_match?,
    require_suboperation: true
  )

  listen([
    :post_first_visible,
    :subs_post_scan_page,
    :subs_post_restored,
    :subs_post_recovery_match
  ])

  @doc false
  def valid_recovery_match?(payload), do: uuid?(payload.page_id) and uuid?(payload.match_ref)

  @doc false
  def valid_restore?(payload) do
    uuid?(payload.source_event_id) and uuid?(payload.restore_ref) and
      is_integer(payload.lifecycle_version) and payload.lifecycle_version > 0 and
      (payload.cursor == "first" or (is_integer(payload.cursor) and payload.cursor > 0))
  end

  @doc false
  @impl true
  def handle(%{type: type} = event, _)
      when type in [:subs_post_restored, :subs_post_recovery_match] do
    CMS.Articles.PostRecovery.run(event)
  end

  def handle(event, _), do: PostPublicationScan.run(event)

  @doc false
  def valid_page?(payload) do
    Enum.all?([payload.source_event_id, payload.occurrence_ref], &uuid?/1) and
      is_integer(payload.after_condition_id) and payload.after_condition_id > 0
  end

  @doc false
  def valid?(payload) do
    valid_deadline?(Map.get(payload, :recovery_deadline)) and
      valid_private_boundary?(Map.get(payload, :private_boundary)) and valid_publication?(payload)
  end

  defp valid_private_boundary?(nil), do: true
  defp valid_private_boundary?(value), do: is_integer(value) and value > 0

  defp valid_deadline?(nil), do: true

  defp valid_deadline?(deadline) when is_integer(deadline) do
    match?({:ok, _}, DateTime.from_unix(deadline))
  end

  defp valid_deadline?(_), do: false

  defp valid_publication?(payload) do
    Enum.all?([:occurrence_ref, :target_ref, :selection_ref], fn field ->
      uuid?(Map.fetch!(payload, field))
    end) and is_integer(payload.scope_ref) and payload.scope_ref > 0 and
      is_binary(payload.community_ref) and String.trim(payload.community_ref) != ""
  end

  defp uuid?(value), do: is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}
end
