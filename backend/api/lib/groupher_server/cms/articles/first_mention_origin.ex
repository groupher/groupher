defmodule GroupherServer.CMS.Articles.FirstMentionOrigin do
  @moduledoc """
  仅固定未启用订阅的 Post 首发原事实。订阅启用后由 PostPublicationEvents 登记 P1。

      首次公开 -> 原发生 -> 提及投递依据
  """
  use GroupherServer.EventHub

  @identity [:occurrence_ref, :target_ref, :scope_ref, :selection_ref, :community_ref]

  event(:post_first_visible,
    required: @identity,
    identity: [:occurrence_ref],
    compare: @identity -- [:occurrence_ref],
    validator: :valid_origin?,
    require_suboperation: true
  )

  @doc false
  defdelegate valid_origin?(payload),
    to: GroupherServer.CMS.Articles.PostPublicationEvents,
    as: :valid?
end
