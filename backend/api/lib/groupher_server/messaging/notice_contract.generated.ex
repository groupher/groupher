# Generated from notice.json by scripts/generate-notice-contract.mjs. Do not edit directly.
defmodule GroupherServer.Messaging.NoticeContract do
  @moduledoc """
  Generated Notice value sets shared by persistence, validation and migrations.

      packages/contracts/notice.json -> NoticeContract -> Notice schema
  """
  @activity_types [
    :upvote,
    :comment,
    :reply,
    :collect,
    :follow,
    :ticket_status,
    :ticket_update,
    :ticket_visibility,
    :article_published
  ]
  @request_types [:article_co_author, :community_admin]
  @request_actions [:invite, :apply, :result]
  @request_events [:created, :decided, :cancelled, :expired]
  @doc "Returns the supported activity Notice types."
  def activity_types, do: @activity_types
  @doc "Returns the request resource types carried by a Notice."
  def request_types, do: @request_types
  @doc "Returns the request actions carried by a Notice."
  def request_actions, do: @request_actions
  @doc "Returns the request lifecycle event types carried by a Notice."
  def request_events, do: @request_events
end
