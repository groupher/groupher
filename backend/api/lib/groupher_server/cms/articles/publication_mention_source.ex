defmodule GroupherServer.CMS.Articles.PublicationMentionSource do
  @moduledoc """
  Blog、Changelog 和 Doc 的独立发布提及来源。

      本文章首次公开 -> 原发生与渠道 -> 当前唯一交付方
  """

  use GroupherServer.EventHub

  @identity [:instance_ref, :scope_ref]
  @original [:article_ref, :thread, :selection_ref, :recipient_id, :actor_id, :occurrence_ref]
  @channel [:generation, :enabled, :preference_ref, :private_boundary, :private_member_id]

  event(:article_publication_mention_waiting,
    required: @identity ++ @original,
    identity: @identity,
    compare: @original,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  event(:article_publication_mention_recorded,
    required: @identity ++ @original,
    identity: @identity,
    optional: @channel,
    compare: @original ++ @channel,
    validator: :valid?,
    require_suboperation: true,
    retention: :retain
  )

  event(:article_publication_mention_retracted,
    required: @identity ++ [:origin_ref],
    identity: @identity,
    compare: [:origin_ref],
    validator: :valid_retraction?,
    require_suboperation: true,
    retention: :retain
  )

  @doc false
  def valid?(data) do
    data.thread in ["blog", "changelog", "doc"] and
      data.occurrence_ref == data.selection_ref and
      GroupherServer.CMS.Articles.EditMention.valid?(data)
  end

  @doc false
  defdelegate valid_retraction?(data), to: GroupherServer.CMS.Articles.EditMention
end
